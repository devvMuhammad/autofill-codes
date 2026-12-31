package app.codes.share;

import android.animation.ArgbEvaluator;
import android.animation.ValueAnimator;
import android.app.Activity;
import android.app.Dialog;
import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.*;
import android.graphics.drawable.*;
import android.text.TextUtils;
import android.view.*;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.animation.DecelerateInterpolator;
import android.widget.*;
import static android.view.ViewGroup.LayoutParams.MATCH_PARENT;
import static android.view.ViewGroup.LayoutParams.WRAP_CONTENT;

/** Presentation shared by the launcher, pairing and Android share sheet. */
final class ShareUi {
    private final Activity app;
    private final ScrollView scroll;
    private final LinearLayout body;
    private LinearLayout sheet;
    private Dialog dialog;
    private final boolean light;
    private final int page, surface, ink, muted, line, accent, tint, mint, brand, danger;
    private final DecelerateInterpolator ease = new DecelerateInterpolator(1.5f);
    private final boolean large, compact;
    private DeviceArt devices;
    private Button test;
    private TextView status;
    private View statusDot;
    private TextView issue;
    private Runnable autoTest;
    private LinearLayout sources;
    private TextView sourceHint;
    private final java.util.Map<String, SourceRow> rows = new java.util.LinkedHashMap<>();

    ShareUi(Activity owner) {
        app = owner;
        page = color(R.color.page);
        surface = color(R.color.surface);
        ink = color(R.color.ink);
        muted = color(R.color.body);
        line = color(R.color.line);
        accent = color(R.color.active);
        tint = color(R.color.tint);
        mint = color(R.color.mint);
        brand = color(R.color.brand);
        danger = color(R.color.danger);
        light = app.getResources().getBoolean(R.bool.light);
        large = app.getResources().getConfiguration().fontScale > 1.18f;
        compact = app.getResources().getConfiguration().screenHeightDp < 850;

        Window window = app.getWindow();
        if (android.os.Build.VERSION.SDK_INT < 35) edgeToEdge(window);
        window.setNavigationBarContrastEnforced(false);
        scroll = new ScrollView(app);
        scroll.setFillViewport(true);
        scroll.setVerticalScrollBarEnabled(false);
        scroll.setBackgroundColor(page);
        scroll.setOnApplyWindowInsetsListener((v, insets) -> {
            Insets safe = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
            v.setPadding(safe.left, safe.top, safe.right, safe.bottom);
            return insets;
        });
        body = column();
        scroll.addView(body, new FrameLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT));
        // Constrain the column on foldables. Reflow rather than scaling the text.
        scroll.addOnLayoutChangeListener((v,l,t,r,b,ol,ot,or,ob) -> {
            int w = r-l-v.getPaddingLeft()-v.getPaddingRight();
            int side = Math.max(dp(w < dp(370) ? 18 : 22), (w-dp(488))/2);
            if (body.getPaddingLeft() != side) body.setPadding(side,dp(compact ? 8 : 12),side,dp(compact ? 14 : 24));
        });
        body.setPadding(dp(22),dp(compact ? 8 : 12),dp(22),dp(compact ? 14 : 24));
        app.setContentView(scroll);
    }

    // Android 15 and later already lay out target-35 activities edge to edge.
    @SuppressWarnings("deprecation")
    private static void edgeToEdge(Window w) { w.setDecorFitsSystemWindows(false); }

    private int color(int res) { return app.getColor(res); }
    private int dp(float v) { return Math.round(v * app.getResources().getDisplayMetrics().density); }
    private LinearLayout column() {
        LinearLayout l = new LinearLayout(app);
        l.setOrientation(LinearLayout.VERTICAL);
        return l;
    }
    private LinearLayout row() {
        LinearLayout l = new LinearLayout(app);
        l.setGravity(Gravity.CENTER_VERTICAL);
        return l;
    }
    private LinearLayout.LayoutParams size(int w, int h, int top) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(w, h);
        lp.topMargin = dp(top);
        return lp;
    }
    private void add(LinearLayout parent, View v, int top) {
        parent.addView(v,size(MATCH_PARENT, WRAP_CONTENT, top));
    }
    private void flex(int min, float weight) {
        body.addView(new Space(app), new LinearLayout.LayoutParams(1, dp(min), weight));
    }
    private void spacer(LinearLayout parent, int width) {
        parent.addView(new Space(app), dp(width), 1);
    }
    private void grow(LinearLayout parent, View v) {
        parent.addView(v, new LinearLayout.LayoutParams(0, WRAP_CONTENT, 1));
    }
    private GradientDrawable shape(int color, int radius, int stroke) {
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(color);
        bg.setCornerRadius(dp(radius));
        if (stroke != 0) bg.setStroke(Math.max(1,dp(0.7f)),stroke);
        return bg;
    }
    private void ripple(View v, int bg, int edge, int radius, boolean darkSurface) {
        v.setBackground(new RippleDrawable(ColorStateList.valueOf(darkSurface ? 0x36ffffff : 0x1e0a4b38),
                bg==0 ? null : shape(bg,radius,edge), shape(Color.WHITE,radius,0)));
    }
    private void textStyle(TextView t, String label, int sp, int weight, int color) {
        t.setText(label);
        t.setTextSize(sp);
        t.setTextColor(color);
        t.setTypeface(Typeface.create(Typeface.DEFAULT, weight, false));
        t.setIncludeFontPadding(false);
        t.setLetterSpacing(sp>=26 ? -0.035f : sp>=16 ? -0.018f : -0.005f);
        t.setLineSpacing(0, 1.1f);
        t.setHyphenationFrequency(android.text.Layout.HYPHENATION_FREQUENCY_NONE);
    }
    private TextView label(String value, int sp, int weight, int color) {
        TextView t = new TextView(app);
        textStyle(t,value,sp,weight,color);
        return t;
    }
    private TextView centered(String value, int sp, int weight, int color, int top) {
        TextView t = label(value,sp,weight,color);
        t.setGravity(Gravity.CENTER);
        add(body,t,top);
        return t;
    }
    private ImageView icon(int resource, int color) {
        ImageView v = new ImageView(app);
        v.setImageResource(resource);
        if (color!=0) v.setColorFilter(color);
        v.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        return v;
    }
    private void touch(View v, Runnable action) {
        v.setFilterTouchesWhenObscured(true);
        v.setFocusable(true);
        v.setOnClickListener(clicked -> action.run());
    }
    private Button button(String text, int fg, int bg, Runnable action) {
        Button b = new Button(app,null,0);
        b.setAllCaps(false);
        b.setGravity(Gravity.CENTER);
        b.setStateListAnimator(null);
        b.setMinimumHeight(dp(56));
        b.setPadding(dp(14),dp(12),dp(14),dp(12));
        textStyle(b,text,17,650,fg);
        ripple(b,bg,0,18, bg==brand || (bg==0 && !light));
        touch(b,action);
        return b;
    }
    private ImageButton iconButton(int resource, String title, Runnable action) {
        ImageButton b = new ImageButton(app,null,0);
        b.setContentDescription(title);
        b.setImageResource(resource);
        b.setColorFilter(ink);
        b.setPadding(dp(12),dp(12),dp(12),dp(12));
        ripple(b,0,0,24,!light);
        touch(b, action);
        return b;
    }

    // Rebuild on navigation only. Permission changes keep the user's scroll position.
    void begin(boolean dashboard, Runnable menu) {
        dismiss();
        rows.clear();
        sources=null;
        sourceHint=null;
        test=null;
        devices=null;
        body.removeAllViews();
        scroll.scrollTo(0,0);
        LinearLayout bar = row();
        ImageView mark = icon(R.drawable.codes,0);
        mark.setBackground(shape(brand,11,light ? 0 : 0x337ff8c6));
        mark.setPadding(dp(6),dp(6),dp(6),dp(6));
        bar.addView(mark,dp(36),dp(36));
        spacer(bar,10);
        grow(bar,label("Codes Share",21,700,ink));
        if (menu != null) {
            ImageButton more = iconButton(dashboard ? R.drawable.more : R.drawable.help,
                    dashboard ? "Manage Mac" : "Help",menu);
            bar.addView(more,dp(48),dp(48));
        }
        add(body,bar,0);
        if (ValueAnimator.areAnimatorsEnabled() && body.isAttachedToWindow()) {
            body.setAlpha(0.5f);
            body.setTranslationY(dp(7));
            body.animate().translationY(0).alpha(1).setDuration(180).setInterpolator(ease).start();
        }
    }

    void hero() {
        flex(14,0.65f);
        DeviceArt art = new DeviceArt(app,false);
        body.addView(art,size(MATCH_PARENT,dp(large ? 136 : compact ? 184 : 213),0));
        if (ValueAnimator.areAnimatorsEnabled()) {
            art.setTranslationY(dp(10));
            art.animate().translationY(0).setDuration(320).setInterpolator(ease).start();
        }
    }
    void welcome(Runnable scan, Runnable bluetooth, Runnable wifi) {
        int height = app.getResources().getConfiguration().screenHeightDp;
        // On short displays give the setup choices priority over the illustration.
        if (height >= (large ? 820 : 740)) hero();
        else flex(0,.35f);
        centered("Connect your Mac",large ? 26 : 31,710,ink,16).setAccessibilityHeading(true);
        String steps = "In Codes on your Mac, choose Pair with QR Code, then Show pairing QR.";
        if (height >= 540 && !large) centered(steps,16,400,muted,12).setLineSpacing(0,1.22f);
        pairingChoices(scan,bluetooth,wifi);
        if (height < 540 || large) centered(steps,15,400,muted,16).setLineSpacing(0,1.22f);
        flex(4,.55f);
    }
    void pairingChoices(Runnable scan, Runnable bluetooth, Runnable wifi) {
        pairingChoice(R.drawable.qr,"Scan QR code","Works on campus Wi-Fi and mobile data",true,scan);
        pairingChoice(R.drawable.bluetooth,"Pair over Bluetooth","No Wi-Fi or cable needed",false,bluetooth);
        pairingChoice(R.drawable.wifi,"Pair over Wi-Fi","Use the same local network",false,wifi);
    }
    private void pairingChoice(int glyph,String name,String hint,boolean primary,Runnable action) {
        LinearLayout item = row();
        int pad = dp(compact ? 14 : 18);
        item.setPadding(dp(16),pad,dp(14),pad);
        ImageView mark = icon(glyph,primary ? brand : accent);
        mark.setBackground(shape(primary ? mint : tint,14,0));
        mark.setPadding(dp(9),dp(9),dp(9),dp(9));
        item.addView(mark,dp(42),dp(42));
        spacer(item,13);
        LinearLayout labels = column();
        add(labels,label(name,17,660,primary ? Color.WHITE : ink),0);
        add(labels,label(hint,13,440,primary ? 0xffb5d3c8 : muted),4);
        grow(item,labels);
        spacer(item,4);
        item.addView(icon(R.drawable.chevron,primary ? mint : muted),dp(20),dp(20));
        item.setContentDescription(name);
        item.setStateDescription(hint);
        item.setAccessibilityDelegate(new View.AccessibilityDelegate() {
            @Override public void onInitializeAccessibilityNodeInfo(View view, AccessibilityNodeInfo node) {
                super.onInitializeAccessibilityNodeInfo(view,node);
                node.setClassName(Button.class.getName());
            }
        });
        ripple(item,primary ? brand : surface,primary ? 0x4480f6c6 : line,21,primary || !light);
        touch(item,action);
        add(body,item,primary ? (compact ? 20 : 28) : 12);
    }
    TextureView camera(Runnable image,Runnable cancel) {
        begin(false,null);
        title("Scan QR code","Click Show pairing QR in Codes on your Mac. Fit the full square in the frame.");
        int side=dp(Math.min(304,Math.max(180,app.getResources().getConfiguration().screenWidthDp-64)));
        TextureView preview=new TextureView(app);
        preview.setContentDescription("Camera preview");
        FrameLayout surface=new FrameLayout(app);
        surface.setBackground(shape(brand,24,line));
        surface.setClipToOutline(true);
        surface.addView(preview,new FrameLayout.LayoutParams(MATCH_PARENT,MATCH_PARENT));
        LinearLayout.LayoutParams lp=size(side,side,24);
        lp.gravity=Gravity.CENTER_HORIZONTAL;
        body.addView(surface,lp);
        centered("Scanned on this phone",14,500,muted,12);
        actions("Open QR image",image,"Cancel",cancel);
        return preview;
    }

    void symbol(int glyph, boolean warn) {
        flex(32,1);
        ImageView v = icon(glyph,warn ? danger : accent);
        v.setBackground(shape(warn ? color(R.color.dangerSurface) : tint,42,0));
        v.setPadding(dp(21),dp(21),dp(21),dp(21));
        LinearLayout.LayoutParams lp = size(dp(84),dp(84),0);
        lp.gravity = Gravity.CENTER_HORIZONTAL;
        body.addView(v,lp);
        if (ValueAnimator.areAnimatorsEnabled()) {
            v.setScaleX(.85f);
            v.setScaleY(.85f);
            v.animate().scaleX(1).scaleY(1).setDuration(240).setInterpolator(ease).start();
        }
    }
    void title(String value, String detail) {
        centered(value,32,710,ink,18).setAccessibilityHeading(true);
        if (detail!=null) {
            TextView t = centered(detail,16,400,muted,12);
            t.setPadding(dp(6),0,dp(6),0);
            t.setLineSpacing(0,1.22f);
        }
    }
    void deviceName(String name, Runnable pick) {
        LinearLayout l = row();
        l.setMinimumHeight(dp(68));
        l.setPadding(dp(18),dp(14),dp(18),dp(14));
        l.addView(icon(R.drawable.laptop,accent),dp(26),dp(26));
        spacer(l,14);
        grow(l,label(name,17,600,ink));
        if (pick!=null) {
            spacer(l,8);
            l.addView(icon(R.drawable.chevron,muted),dp(20),dp(20));
            touch(l,pick);
            l.setContentDescription(name);
        }
        ripple(l,surface,line,20,!light);
        add(body,l,14);
    }
    void token(String value) {
        TextView t = centered(value,36,600,mint,26);
        t.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
        t.setLetterSpacing(.04f);
        t.setTextDirection(View.TEXT_DIRECTION_LTR);
        t.setBackground(shape(brand,22,0x297ff8c6));
        t.setPadding(dp(8),dp(24),dp(8),dp(24));
        t.setMaxLines(1);
        t.setAutoSizeTextTypeUniformWithConfiguration(16,36,1,android.util.TypedValue.COMPLEX_UNIT_SP);
    }
    void actions(String primary, Runnable go, String secondary, Runnable cancel) {
        flex(28,1);
        if (go!=null) add(body,button(primary,light ? Color.WHITE : brand,light ? brand : mint,go),0);
        if (cancel!=null) add(body,button(secondary,muted,0,cancel),6);
    }
    void waiting() {
        LinearLayout.LayoutParams lp = size(dp(27),dp(27),24);
        lp.gravity = Gravity.CENTER_HORIZONTAL;
        body.addView(new Spinner(accent),lp);
    }

    /** Same twelve fading strokes as Fetching on the Mac. No idle animation. */
    private final class Spinner extends View {
        private final Paint brush = new Paint(Paint.ANTI_ALIAS_FLAG);
        private boolean visible;
        Spinner(int color) {
            super(app);
            brush.setColor(color);
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        }
        @Override public void onVisibilityAggregated(boolean shown) {
            super.onVisibilityAggregated(shown);
            visible = shown;
            if (shown) invalidate();
        }
        @Override protected void onDraw(Canvas canvas) {
            boolean animate = visible && ValueAnimator.areAnimatorsEnabled();
            float phase = animate ? (android.os.SystemClock.uptimeMillis()%1200)/1200f : 0;
            canvas.save();
            canvas.translate(getWidth()/2f,getHeight()/2f);
            canvas.scale(getWidth()/20f,getHeight()/20f);
            for (int i=0;i<12;i++) {
                float age=(1 + phase - i/12f)%1;
                brush.setAlpha(Math.round(255*(1-.86f*age)));
                canvas.drawRoundRect(-.8f,-9,.8f,-4.5f,.8f,.8f,brush);
                canvas.rotate(30);
            }
            canvas.restore();
            if (animate) postInvalidateDelayed(42);
        }
    }

    private final class DeviceCard extends LinearLayout {
        private final Paint dots = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint aura = new Paint();
        DeviceCard() {
            super(app);
            setGravity(Gravity.CENTER_VERTICAL);
            setWillNotDraw(false);
            setClipToOutline(true);
            GradientDrawable bg = new GradientDrawable(GradientDrawable.Orientation.TL_BR,
                new int[]{0xff142424,0xff0c1a1c,0xff102b2b});
            bg.setCornerRadius(dp(26));
            bg.setStroke(dp(.8f),0x2989eaca);
            setBackground(bg);
        }
        @Override protected void onSizeChanged(int w,int h,int oldW,int oldH) {
            super.onSizeChanged(w,h,oldW,oldH);
            if (w>0) aura.setShader(new RadialGradient(w*.84f,h*.8f,w*.55f,0x75288270,0x00288270,Shader.TileMode.CLAMP));
        }
        @Override protected void onDraw(Canvas c) {
            super.onDraw(c);
            float w=getWidth(), h=getHeight();
            c.drawRect(0,0,w,h,aura);
            for (float x=w-dp(10);x>w*.42f;x-=dp(13)) {
                dots.setColor(0x49a8ffe1);
                dots.setAlpha((int)(76*(x/w-.42f)));
                for (float y=dp(12);y<h;y+=dp(13)) c.drawCircle(x,y,dp(.8f),dots);
            }
        }
    }

    private Spinner testing;
    void mac(String name, Runnable onTest) {
        autoTest = onTest;
        DeviceCard card = new DeviceCard();
        LinearLayout left = column();
        LinearLayout state = row();
        statusDot = new View(app);
        statusDot.setBackground(shape(mint,5,0));
        state.addView(statusDot,dp(8),dp(8));
        testing = new Spinner(mint);
        testing.setVisibility(View.GONE);
        state.addView(testing,dp(16),dp(16));
        spacer(state,8);
        status = label("Paired",14,580,mint);
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        grow(state,status);
        add(left,state,0);
        TextView machine = label(name,24,680,Color.WHITE);
        machine.setMaxLines(2);
        machine.setEllipsize(TextUtils.TruncateAt.END);
        machine.setAccessibilityHeading(true);
        machine.setLetterSpacing(-.03f);
        add(left,machine,7);
        test = button("Test connection",brand,mint,onTest);
        textStyle(test,"Test connection",14,660,brand);
        test.setPadding(dp(13),dp(10),dp(13),dp(10));
        test.setMinimumHeight(dp(48));
        ripple(test,mint,0,24,false);
        left.addView(test,size(WRAP_CONTENT,WRAP_CONTENT,compact ? 16 : 21));
        // At large font sizes the full card width belongs to the device name.
        if (large || app.getResources().getConfiguration().screenWidthDp < 350) {
            card.setPadding(dp(22),dp(24),dp(22),dp(24));
            card.addView(left, MATCH_PARENT, WRAP_CONTENT);
        } else {
            int vertical = dp(compact ? 17 : 22);
            card.setPadding(dp(22),vertical,dp(6),vertical);
            card.addView(left,new LinearLayout.LayoutParams(0,WRAP_CONTENT,1.08f));
            devices = new DeviceArt(app,true);
            card.addView(devices,new LinearLayout.LayoutParams(0,dp(130),1));
        }
        add(body,card,compact ? 12 : 20);
        issue = label("",14,480,danger);
        issue.setBackground(shape(color(R.color.dangerSurface),16,0));
        issue.setPadding(dp(16),dp(14),dp(16),dp(14));
        issue.setVisibility(View.GONE);
        add(body,issue,10);
    }

    void connections(Runnable manage) {
        LinearLayout options = option(R.drawable.globe,"Connections",false,manage);
        options.setPadding(dp(16),dp(10),dp(16),dp(10));
        ripple(options,surface,line,18,!light);
        add(body,options,10);
    }

    void failed(MacConnection.Route only, Runnable retry) {
        if (test==null) return;
        String reason="Check that receiving is on in Codes. On campus Wi-Fi, try internet sharing.";
        if (only==MacConnection.Route.BLUETOOTH)
            reason="Turn on Bluetooth on both devices. In Codes on your Mac, choose Android → ⋯ → Enable Bluetooth.";
        if (only==MacConnection.Route.USB)
            reason="Check the cable and choose Android → ⋯ → Reconnect USB on your Mac.";
        if (only==MacConnection.Route.INTERNET)
            reason="Check that Internet is on in Codes on your Mac. If you turned it off and on, set up internet again on this phone.";
        if (only==MacConnection.Route.WIFI)
            reason="The Mac didn’t answer over Wi-Fi. Campus networks can block nearby devices. Try internet sharing.";
        issue.setText(reason);
        connection(Connection.UNREACHABLE);
        touch(test,retry);
    }

    void enrollmentFailed(Runnable retry) {
        if (test==null) return;
        issue.setText("Enable Internet in Codes on your Mac. Wait until it’s ready and connect over USB, Bluetooth or Wi-Fi to finish setup.");
        connection(Connection.UNREACHABLE);
        touch(test,retry);
    }

    enum Connection { PAIRED, CHECKING, OK, USB, BLUETOOTH, INTERNET, UNREACHABLE }
    void connection(Connection state) {
        if (test==null) return;
        if (devices != null) devices.state(state);
        if (state!=Connection.UNREACHABLE) touch(test,autoTest);
        boolean busy = state==Connection.CHECKING;
        boolean failed = state==Connection.UNREACHABLE;
        status.setText(failed ? "No response" : busy ? "Checking" : state==Connection.USB ? "Connected via USB" :
            state==Connection.INTERNET ? "Connected via internet" :
            state==Connection.BLUETOOTH ? "Connected via Bluetooth" : state==Connection.OK ? "Connected via Wi-Fi" : "Paired");
        status.setTextColor(failed ? 0xffffc08b : mint);
        statusDot.setVisibility(busy ? View.GONE : View.VISIBLE);
        statusDot.setBackground(shape(failed ? 0xffffbd85 : mint,5,0));
        testing.setVisibility(busy ? View.VISIBLE : View.GONE);
        test.setText(failed ? "Try again" : "Test connection");
        test.setEnabled(!busy);
        test.setAlpha(busy ? .65f : 1f);
        issue.setVisibility(failed ? View.VISIBLE : View.GONE);
    }

    void sourceHeader(Runnable help) {
        LinearLayout head = row();
        TextView title = label("Code sources",19,680,ink);
        title.setAccessibilityHeading(true);
        grow(head,title);
        ImageButton info = iconButton(R.drawable.help,"How sharing works",help);
        info.setPadding(dp(14),dp(14),dp(14),dp(14));
        info.setColorFilter(muted);
        head.addView(info,dp(48),dp(48));
        add(body,head,compact ? 10 : 17);
        sourceHint = label("",14,460,muted);
        sourceHint.setLineSpacing(0,1.15f);
        sourceHint.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        add(body,sourceHint,0);
        sources = column();
        sources.setBackground(shape(surface,24,line));
        sources.setClipToOutline(true);
        add(body,sources,12);
    }

    /** The row owns touch and accessibility. This view only draws its state. */
    private final class Toggle extends View {
        private final Paint brush = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final int off = color(R.color.track);
        private final int on = light ? 0xff098965 : mint;
        private final ArgbEvaluator mix = new ArgbEvaluator();
        private boolean checked;
        private float fraction;
        private ValueAnimator motion;

        Toggle() {
            super(app);
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        }
        void setChecked(boolean value) {
            if (value==checked) return;
            checked=value;
            if (motion!=null) motion.cancel();
            float end = checked ? 1f : 0f;
            if (!isLaidOut() || !ValueAnimator.areAnimatorsEnabled()) {
                fraction=end;
                invalidate();
                return;
            }
            motion = ValueAnimator.ofFloat(fraction,end);
            motion.setDuration(190);
            motion.setInterpolator(ease);
            motion.addUpdateListener(a -> {
                fraction = (float)a.getAnimatedValue();
                invalidate();
            });
            motion.start();
        }
        @Override protected void onDraw(Canvas c) {
            float w=getWidth(), h=getHeight(), r=h/2;
            float cx = r + (w-h)*fraction;
            brush.setColor((int)mix.evaluate(fraction,off,on));
            c.drawRoundRect(0,0,w,h,r,r,brush);
            brush.setColor(0x19000000);
            c.drawCircle(cx,r+dp(.6f),r-dp(2.5f),brush);
            brush.setColor((int)mix.evaluate(fraction,Color.WHITE,light ? Color.WHITE : brand));
            c.drawCircle(cx,r,r-dp(3),brush);
        }
        @Override protected void onDetachedFromWindow() {
            if (motion!=null) motion.end();
            super.onDetachedFromWindow();
        }
    }

    /** One focus stop for the switch, its title and its touch target. */
    private final class SourceRow extends LinearLayout {
        private final Toggle control;
        private final Paint divider = new Paint();
        private final TextView subtitle;
        private final String detail;
        private boolean declined;
        SourceRow(int logo, String name, String description, boolean nested, Runnable action) {
            super(app);
            detail = description;
            divider.setColor(line);
            setGravity(Gravity.CENTER_VERTICAL);
            int pad = dp(nested ? 10 : compact ? 12 : 16);
            setPadding(dp(17),pad,dp(17),pad);
            setMinimumHeight(dp(nested ? 64 : compact ? 71 : 78));
            if (nested) {
                ImageView glyph = icon(logo,muted);
                glyph.setPadding(dp(8),dp(8),dp(8),dp(8));
                addView(glyph,dp(40),dp(40));
            } else addView(icon(logo,0),dp(40),dp(40));
            spacer(this,14);
            LinearLayout text = column();
            add(text,label(name,nested ? 15 : 17,620,ink),0);
            subtitle = label(description,13,400,muted);
            add(text,subtitle,3);
            grow(this,text);
            spacer(this,10);
            control = new Toggle();
            addView(control,dp(46),dp(28));
            setDescendantFocusability(FOCUS_BLOCK_DESCENDANTS);
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_YES);
            setContentDescription(name);
            text.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
            ripple(this,nested ? (light ? 0xfff9fbfa : 0xff161b1c) : 0,0,0,!light);
            touch(this,action);
        }

        @Override public boolean onInterceptTouchEvent(MotionEvent event) { return true; }
        @Override public void onInitializeAccessibilityNodeInfo(AccessibilityNodeInfo node) {
            super.onInitializeAccessibilityNodeInfo(node);
            node.setClassName(Switch.class.getName());
            node.setCheckable(true);
            node.setChecked(control.checked);
            node.setText(getContentDescription());
        }
        void update(boolean enabled, boolean needsAccess) {
            control.setChecked(enabled);
            subtitle.setText(needsAccess ? "Tap to review access" : detail);
            subtitle.setTextColor(needsAccess ? danger : muted);
            setStateDescription(needsAccess ? "Permission needed" : enabled ? "On" : "Off");
        }

        @Override protected void dispatchDraw(Canvas canvas) {
            super.dispatchDraw(canvas);
            if (this != sources.getChildAt(sources.getChildCount()-1)) {
                canvas.drawRect(dp(71),getHeight()-Math.max(1,dp(.6f)),getWidth()-dp(18),getHeight(),divider);
            }
        }
    }

    void source(String id, int icon, String name, String subtitle, Runnable tap) {
        SourceRow row = new SourceRow(icon,name,subtitle,PhoneOffer.MATCH_SITES.equals(id),tap);
        rows.put(id,row);
        add(sources,row,0);
    }
    void missingAccess(String id) {
        SourceRow view = rows.get(id);
        if (view != null) view.declined = true;
    }

    void refreshSources() {
        android.content.SharedPreferences prefs = app.getSharedPreferences("link",Context.MODE_PRIVATE);
        boolean sms = false;
        int enabled = 0;
        boolean missing = false;
        for (String id : rows.keySet()) {
            SourceRow view = rows.get(id);
            if (PhoneOffer.MATCH_SITES.equals(id)) {
                view.setVisibility(sms ? View.VISIBLE : View.GONE);
                view.update(sms && prefs.getBoolean(id,false),false);
            } else {
                boolean wanted = prefs.getBoolean(id,false);
                boolean allowed = (wanted || view.declined) && PhoneOffer.permitted(app,id);
                if (allowed) view.declined = false;
                boolean on = wanted && allowed;
                boolean needsAccess = view.declined || (wanted && !on);
                if (on) enabled++;
                if (needsAccess) missing=true;
                view.update(on,needsAccess);
                if (PhoneOffer.SMS.equals(id)) sms=on;
            }
        }
        if (sourceHint!=null) {
            String hint = missing ? "Review access below to finish setup." :
                enabled==0 ? "Turn on a source to get codes on your Mac." :
                (enabled==1 ? "1 source on" : enabled + " sources on") + " · Use your Mac shortcut in a code field.";
            sourceHint.setTextColor(missing ? danger : enabled==0 ? muted : accent);
            if (!TextUtils.equals(sourceHint.getText(),hint)) sourceHint.setText(hint);
        }
    }
    void manual(Runnable how) {
        LinearLayout item = option(R.drawable.share,"Share a code manually",false,how);
        item.setPadding(dp(18),dp(15),dp(16),dp(15));
        ripple(item,surface,line,20,!light);
        add(body,item,14);
        LinearLayout note = row();
        note.setGravity(Gravity.TOP);
        note.setPadding(dp(8),0,dp(8),0);
        note.addView(icon(R.drawable.lock,muted),size(dp(16),dp(16),1));
        spacer(note,8);
        TextView copy = label("Your Mac has 30 seconds to request a code. Messages stay on your phone.",13,400,muted);
        copy.setLineSpacing(0,1.18f);
        grow(note,copy);
        add(body,note,compact ? 14 : 19);
    }

    private LinearLayout option(int glyph,String title,boolean destructive,Runnable action) {
        LinearLayout l = row();
        l.setPadding(dp(6),dp(13),dp(6),dp(13));
        l.setMinimumHeight(dp(56));
        l.addView(icon(glyph,destructive ? danger : accent),dp(22),dp(22));
        spacer(l,14);
        grow(l,label(title,16,560,destructive ? danger : ink));
        spacer(l,6);
        if (!destructive) l.addView(icon(R.drawable.chevron,muted),dp(19),dp(19));
        l.setContentDescription(title);
        ripple(l,0,0,14,!light);
        touch(l,action);
        return l;
    }

    /** Keep confirmation and permission details local to the screen that requested them. */
    void openSheet(int glyph, String title, String detail, boolean warning) {
        dismiss();
        dialog = new Dialog(app,android.R.style.Theme_Material_Dialog_NoActionBar);
        dialog.setCanceledOnTouchOutside(true);
        Window w = dialog.getWindow();
        w.addFlags(WindowManager.LayoutParams.FLAG_SECURE | WindowManager.LayoutParams.FLAG_DIM_BEHIND);
        w.setDimAmount(.46f);
        w.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
        w.setGravity(Gravity.BOTTOM|Gravity.CENTER_HORIZONTAL);
        w.setWindowAnimations(android.R.style.Animation_Dialog);
        ScrollView container = new ScrollView(app);
        container.setVerticalScrollBarEnabled(false);
        container.setPadding(dp(12),dp(12),dp(12),dp(12));
        sheet = column();
        sheet.setBackground(shape(surface,28,line));
        sheet.setPadding(dp(23),dp(22),dp(23),dp(20));
        container.addView(sheet,MATCH_PARENT,WRAP_CONTENT);
        LinearLayout top = row();
        ImageView mark = icon(glyph,warning ? danger : accent);
        mark.setBackground(shape(warning ? color(R.color.dangerSurface) : tint,15,0));
        mark.setPadding(dp(12),dp(12),dp(12),dp(12));
        top.addView(mark,dp(48),dp(48));
        grow(top,new Space(app));
        top.addView(iconButton(R.drawable.close,"Close",this::dismiss),dp(48),dp(48));
        add(sheet,top,0);
        TextView heading = label(title,24,680,ink);
        heading.setAccessibilityHeading(true);
        add(sheet,heading,18);
        if (detail!=null) {
            TextView desc = label(detail,15,400,muted);
            desc.setLineSpacing(0,1.22f);
            add(sheet,desc,11);
        }
        sheet.addView(new Space(app),1,dp(14));
        dialog.setContentView(container);
        dialog.setTitle(title);
        dialog.setOnDismissListener(d -> {
            if (dialog == d) { dialog=null; sheet=null; }
        });
        int max = app.getWindowManager().getCurrentWindowMetrics().getBounds().width();
        w.setLayout(Math.min(max,dp(536)),WRAP_CONTENT);
        dialog.show();
    }

    void sheetAction(int icon,String title,boolean destructive,Runnable go) {
        add(sheet,option(icon,title,destructive,() -> { dismiss(); go.run(); }),2);
    }
    void confirm(String action, boolean destructive, Runnable next) {
        int bg = destructive ? (light ? danger : 0xffb52e28) : light ? brand : mint;
        add(sheet,button(action,light || destructive ? Color.WHITE : brand,bg,() -> { dismiss(); next.run(); }),8);
        if (destructive) add(sheet,button("Cancel",muted,0,this::dismiss),3);
    }
    void dismiss() {
        if (dialog!=null) dialog.dismiss();
        dialog=null;
        sheet=null;
    }
}
