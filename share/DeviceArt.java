package app.codes.share;

import android.content.Context;
import android.graphics.*;
import android.view.View;

/** A scalable, decorative illustration. It never uses the contents of a real code. */
final class DeviceArt extends View {
    private final Paint p = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.DITHER_FLAG);
    private final RectF rect = new RectF();
    private final Path path = new Path();
    private final boolean compact;
    private final boolean light;
    private ShareUi.Connection state = ShareUi.Connection.PAIRED;

    DeviceArt(Context context, boolean compact) {
        super(context);
        this.compact = compact;
        light = context.getResources().getBoolean(R.bool.light);
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
    }

    void state(ShareUi.Connection value) {
        state = value;
        invalidate();
    }

    private Paint fill(int color) {
        p.setShader(null);
        p.setStyle(Paint.Style.FILL);
        p.setColor(color);
        return p;
    }

    private Paint gradient(float x1, float y1, float x2, float y2, int... colors) {
        fill(Color.WHITE);
        p.setShader(new LinearGradient(x1, y1, x2, y2, colors, null, Shader.TileMode.CLAMP));
        return p;
    }

    private void glow(Canvas c, float x, float y, float radius, int color) {
        fill(Color.WHITE);
        p.setShader(new RadialGradient(x, y, radius, color, color & 0x00ffffff, Shader.TileMode.CLAMP));
        c.drawCircle(x, y, radius, p);
    }

    private void round(Canvas c, float l, float t, float r, float b, float radius, Paint paint) {
        c.drawRoundRect(l, t, r, b, radius, radius, paint);
    }

    private void clip(Canvas c, float l, float t, float r, float b, float radius) {
        path.reset();
        rect.set(l, t, r, b);
        path.addRoundRect(rect, radius, radius, Path.Direction.CW);
        c.clipPath(path);
    }

    /** Folded bands of light, clipped to each device's own screen. */
    private void wallpaper(Canvas c) {
        c.drawRect(0, 0, 212, 130, gradient(0, 0, 125, 155, 0xff0a2328, 0xff06605c, 0xff11be91));
        glow(c, 140, -16, 105, 0xd381ffce);
        path.reset();
        path.moveTo(-2, 114);
        path.cubicTo(66, 85, 49, 26, 142, 35);
        path.cubicTo(182, 39, 183, -12, 216, -10);
        path.lineTo(216, 131); path.lineTo(-2, 131); path.close();
        c.drawPath(path, gradient(96, 19, 122, 85, 0xffa3ffdb, 0xff24d9b2, 0xff006565));
        path.reset();
        path.moveTo(-2, 122);
        path.cubicTo(86, 69, 131, 133, 216, 2);
        path.lineTo(216, 131); path.lineTo(-2, 131); path.close();
        c.drawPath(path, gradient(105, 71, 128, 132, 0xff7afdc6, 0xff11ba8c, 0xff04564e));
        path.reset();
        path.moveTo(29, 131);
        path.cubicTo(105, 101, 140, 148, 212, 65);
        path.lineTo(212, 131); path.close();
        c.drawPath(path, gradient(157, 90, 187, 127, 0xff11d6ab, 0xff02454b));
    }

    private void laptop(Canvas c) {
        c.save();
        c.translate(42, 38);
        // Aluminium rim, glass bezel, then the notch.
        round(c, -2,-2,214,138,12, gradient(0,0,180,120,0xff95a2a3,0xffedf4f3,0xff515b61,0xffc7cfca));
        round(c, 0,0,212,137,10, fill(0xff081014));
        c.save();
        clip(c, 5,5,207,130,6);
        wallpaper(c);
        c.restore();
        round(c, 87,2,125,10,3.8f,fill(0xff091014));
        c.drawCircle(106,6,1.35f,fill(0xff303e48));
        // Six anonymous dots on a floating glass panel.
        round(c, 43,49,169,92,13,fill(0x2901181a));
        round(c, 43,46,169,89,13,fill(0xffe9fff7));
        round(c, 44,47,168,88,12,gradient(60,47,112,88,0xffffffff,0xffd5fff2));
        for (int i=0; i<6; i++)
            c.drawCircle(62 + i * 17 + (i >= 3 ? 3 : 0), 67.5f, 4.8f, fill(0xff0c3c35));
        round(c, -19,134,231,141,3,gradient(-19,0,231,0,
            0xff708481,0xffd9e8e7,0xfff9fdfb,0xffa1b0b3,0xff4a5b5d));
        round(c, 84,134,128,137,2,fill(0xff839491));
        round(c, -15,140,227,144,3,gradient(0,140,0,144,0xff859492,0xff354446));
        c.restore();
    }

    private void phone(Canvas c) {
        c.save();
        c.translate(218,65);
        c.rotate(8,33,65);
        round(c,-6,3,70,139,17,fill(0x44081616));
        round(c,-1,27,3,45,1.5f,fill(0xff91a1a1));
        round(c,-1,50,3,68,1.5f,fill(0xff91a1a1));
        round(c,67,40,71,68,1.5f,fill(0xff91a1a1));
        round(c,0,0,70,135,15,gradient(0,0,70,135,0xffe5efeb,0xff6a767b,0xffd6e5e0,0xff546365));
        round(c,1.7f,1.7f,68.3f,133.3f,13.3f,fill(0xff080f12));
        c.save();
        clip(c,4.6f,4.6f,65.4f,130.4f,10.4f);
        c.drawRect(0,0,70,135,gradient(0,0,64,127,0xff1a5147,0xff082528,0xff0b171b));
        glow(c,30,65,58,0x5221eaa8);
        c.drawCircle(35,10,2.4f,fill(0xff061312));
        boolean failed = state == ShareUi.Connection.UNREACHABLE;
        c.drawCircle(35,65,24,fill(failed ? 0x29ffbd85 : 0x298ffcd8));
        c.drawCircle(35,65,18,fill(failed ? 0xffffbd85 : 0xff8affd2));
        int ink = failed ? 0xff743321 : 0xff074b39;
        path.reset();
        if (failed) {
            path.moveTo(35,56); path.lineTo(35,67);
            c.drawCircle(35,73,2.1f,fill(ink));
        } else if (state == ShareUi.Connection.CHECKING) {
            for (int x=28; x<45; x+=7) c.drawCircle(x,65,2.2f,fill(ink));
        } else if (compact) {
            path.moveTo(27,65); path.lineTo(32,70); path.lineTo(43,59);
        } else {
            path.addCircle(40,65,5,Path.Direction.CW);
            path.moveTo(35,65); path.lineTo(25,65); path.lineTo(25,68);
            path.moveTo(30,65); path.lineTo(30,68);
        }
        fill(ink).setStyle(Paint.Style.STROKE);
        p.setStrokeWidth(3.9f);
        p.setStrokeJoin(Paint.Join.ROUND);
        p.setStrokeCap(Paint.Cap.ROUND);
        c.drawPath(path,p);
        round(c,23,124,47,126,1,fill(0xaaffffff));
        c.restore();
        c.restore();
    }

    @Override protected void onDraw(Canvas c) {
        float w=getWidth(), h=getHeight();
        if (w == 0 || h == 0) return;
        c.save();
        float s = Math.min(w/320f, h/224f);
        c.translate((w-320*s)/2, (h-224*s)/2);
        c.scale(s,s);
        if (!compact) {
            c.save();
            c.scale(1,.7f,160,110);
            glow(c,160,110,150,light ? 0x8388ffd3 : 0x6a0ba573);
            c.restore();
            for (int y=0;y<14;y++) for (int x=0;x<24;x++) {
                float dx=x*14-161, dy=y*14-91;
                float alpha=1 - (dx*dx/27500 + dy*dy/13225);
                if (alpha>0) c.drawCircle(160+dx,104+dy,1.15f,fill(
                    (Math.round(98*alpha)<<24) | (light ? 0x16865e : 0x74ffce)));
            }
        }
        c.save();
        c.scale(1,0.12f,160,182);
        glow(c,160,182,154,light && !compact ? 0x5f10372e : 0xc8000506);
        c.restore();
        laptop(c);
        phone(c);
        c.restore();
    }
}
