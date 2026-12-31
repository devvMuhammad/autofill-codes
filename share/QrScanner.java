package app.codes.share;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;
import android.graphics.*;
import android.hardware.camera2.*;
import android.hardware.camera2.params.StreamConfigurationMap;
import android.media.Image;
import android.media.ImageReader;
import android.net.Uri;
import android.os.*;
import android.util.Size;
import android.view.Surface;
import android.view.TextureView;
import com.google.zxing.BinaryBitmap;
import com.google.zxing.LuminanceSource;
import com.google.zxing.PlanarYUVLuminanceSource;
import com.google.zxing.RGBLuminanceSource;
import com.google.zxing.ReaderException;
import com.google.zxing.common.HybridBinarizer;
import com.google.zxing.qrcode.QRCodeReader;
import java.io.*;
import java.util.Arrays;
import java.util.function.Consumer;

/** Foreground-only QR capture. Decode luminance on the camera thread.
 * Frames never leave the device and are never saved. */
final class QrScanner implements TextureView.SurfaceTextureListener, Closeable {
    private final Context app;
    private final TextureView preview;
    private final Consumer<String> result;
    private final HandlerThread thread = new HandlerThread("Codes QR");
    private final Handler camera;
    private final Handler main = new Handler(Looper.getMainLooper());
    private volatile boolean closed;
    private CameraDevice device;
    private ImageReader reader;
    private Surface surface;
    private long nextFrame;
    private byte[] pixels;

    QrScanner(TextureView view, Consumer<String> result) {
        this.app = view.getContext().getApplicationContext();
        this.preview = view;
        this.result = result;
        thread.start();
        camera = new Handler(thread.getLooper());
        preview.setSurfaceTextureListener(this);
        if (view.isAvailable()) onSurfaceTextureAvailable(view.getSurfaceTexture(),view.getWidth(),view.getHeight());
    }

    private void finish(String text) {
        main.post(() -> {
            if (closed) return;
            close();
            result.accept(text);
        });
    }

    @Override public void close() {
        if (closed) return;
        closed = true;
        preview.setSurfaceTextureListener(null);
        camera.post(() -> {
            if (device != null) device.close();
            if (reader != null) reader.close();
            if (surface != null) surface.release();
            pixels = null;
            thread.quitSafely();
        });
    }

    @Override public void onSurfaceTextureAvailable(SurfaceTexture texture, int w, int h) {
        camera.post(() -> open(texture));
    }
    @Override public boolean onSurfaceTextureDestroyed(SurfaceTexture texture) { close(); return true; }
    @Override public void onSurfaceTextureSizeChanged(SurfaceTexture t,int w,int h) {}
    @Override public void onSurfaceTextureUpdated(SurfaceTexture t) {}

    private void open(SurfaceTexture texture) {
        if (closed) return;
        try {
            CameraManager manager = app.getSystemService(CameraManager.class);
            String chosen = null;
            for (String id : manager.getCameraIdList()) {
                Integer lens = manager.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING);
                if (chosen == null) chosen = id;
                if (lens != null && lens == CameraCharacteristics.LENS_FACING_BACK) { chosen = id; break; }
            }
            if (chosen == null || app.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED)
                throw new IOException();
            CameraCharacteristics info = manager.getCameraCharacteristics(chosen);
            StreamConfigurationMap caps = info.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
            Size best = null;
            for (Size candidate : caps.getOutputSizes(ImageFormat.YUV_420_888)) {
                if (candidate.getWidth()>1440 || candidate.getHeight()>1080 ||
                    !Arrays.asList(caps.getOutputSizes(SurfaceTexture.class)).contains(candidate)) continue;
                if (best==null || candidate.getHeight()>best.getHeight()) best=candidate;
            }
            if (best==null) throw new IOException();
            int w=best.getWidth(), h=best.getHeight();
            texture.setDefaultBufferSize(w,h);
            surface = new Surface(texture);
            reader = ImageReader.newInstance(w,h,ImageFormat.YUV_420_888,3);
            reader.setOnImageAvailableListener(this::analyze,camera);
            main.post(() -> {
                if (closed) return;
                // The preview and the decoder show the same central square.
                Matrix transform = new Matrix();
                if (app.getResources().getConfiguration().orientation == android.content.res.Configuration.ORIENTATION_PORTRAIT)
                    transform.setScale(1,(float)w/h,preview.getWidth()*.5f,preview.getHeight()*.5f);
                else transform.setScale((float)w/h,1,preview.getWidth()*.5f,preview.getHeight()*.5f);
                preview.setTransform(transform);
            });
            manager.openCamera(chosen,new CameraDevice.StateCallback() {
                @Override public void onOpened(CameraDevice d) {
                    if (closed) { d.close(); return; }
                    device = d;
                    begin(info);
                }
                @Override public void onDisconnected(CameraDevice d) { d.close(); finish(null); }
                @Override public void onError(CameraDevice d,int error) { d.close(); finish(null); }
            },camera);
        } catch (IOException | CameraAccessException | RuntimeException e) { finish(null); }
    }

    @SuppressWarnings("deprecation")
    private void begin(CameraCharacteristics info) {
        try {
            Surface frames=reader.getSurface();
            device.createCaptureSession(Arrays.asList(surface,frames),new CameraCaptureSession.StateCallback() {
                @Override public void onConfigured(CameraCaptureSession session) {
                    if (closed) { session.close(); return; }
                    try {
                        CaptureRequest.Builder request=device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
                        request.addTarget(surface);
                        request.addTarget(frames);
                        int[] modes=info.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES);
                        if (modes!=null) for (int mode:modes)
                            if (mode==CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
                                request.set(CaptureRequest.CONTROL_AF_MODE,mode);
                        session.setRepeatingRequest(request.build(),null,camera);
                    } catch (CameraAccessException | RuntimeException e) { finish(null); }
                }
                @Override public void onConfigureFailed(CameraCaptureSession session) { finish(null); }
            },camera);
        } catch (CameraAccessException | RuntimeException e) { finish(null); }
    }

    private void analyze(ImageReader source) {
        if (closed) return;
        try (Image frame=source.acquireLatestImage()) {
            long now=SystemClock.elapsedRealtime();
            if (frame==null || now<nextFrame) return;
            nextFrame=now+160;
            Image.Plane y=frame.getPlanes()[0];
            if (y.getPixelStride()!=1) { finish(null); return; }
            int width=frame.getWidth(),height=frame.getHeight(),size=Math.min(width,height);
            if (pixels==null) pixels=new byte[size*size];
            java.nio.ByteBuffer data=y.getBuffer();
            int start=data.position()+(height-size)/2*y.getRowStride()+(width-size)/2;
            for (int r=0;r<size;r++) {
                data.position(start+r*y.getRowStride());
                data.get(pixels,r*size,size);
            }
            String text=decode(new PlanarYUVLuminanceSource(pixels,size,size,0,0,size,size,false));
            if (text!=null) finish(text);
        } catch (RuntimeException e) { finish(null); }
    }

    private static String decode(LuminanceSource pixels) {
        try { return new QRCodeReader().decode(new BinaryBitmap(new HybridBinarizer(pixels))).getText(); }
        catch (ReaderException | RuntimeException ignored) { return null; }
    }

    // Only the single image explicitly selected in the system picker.
    static String image(Context context, Uri uri) throws IOException {
        if (uri==null || !"content".equals(uri.getScheme())) throw new IOException();
        try (InputStream input=context.getContentResolver().openInputStream(uri);
             ByteArrayOutputStream bytes=new ByteArrayOutputStream()) {
            if (input==null) throw new IOException();
            byte[] chunk=new byte[8192];
            int n;
            while ((n=input.read(chunk))!=-1) {
                if (bytes.size()+n>6*1024*1024) throw new IOException();
                bytes.write(chunk,0,n);
            }
            byte[] data=bytes.toByteArray();
            BitmapFactory.Options opts=new BitmapFactory.Options();
            opts.inJustDecodeBounds=true;
            BitmapFactory.decodeByteArray(data,0,data.length,opts);
            int max=Math.max(opts.outWidth,opts.outHeight);
            if (max>12000 || Math.min(opts.outWidth,opts.outHeight)<64) throw new IOException();
            opts.inJustDecodeBounds=false;
            opts.inSampleSize=1;
            while (max/opts.inSampleSize>1600) opts.inSampleSize*=2;
            Bitmap bitmap=BitmapFactory.decodeByteArray(data,0,data.length,opts);
            if (bitmap==null) throw new IOException();
            int w=bitmap.getWidth(),h=bitmap.getHeight();
            int[] rgb=new int[w*h];
            bitmap.getPixels(rgb,0,w,0,0,w,h);
            bitmap.recycle();
            RGBLuminanceSource source = new RGBLuminanceSource(w,h,rgb);
            String found=decode(source);
            if (found!=null) return found;
            // Direct exports can be perfectly aligned. Bypass finder-pattern
            // detection in that case, while keeping normal detection for photos.
            try {
                return new QRCodeReader().decode(new BinaryBitmap(new HybridBinarizer(source)),
                    java.util.Collections.singletonMap(com.google.zxing.DecodeHintType.PURE_BARCODE,true)).getText();
            } catch (ReaderException ignored) { return null; }
        }
    }
}
