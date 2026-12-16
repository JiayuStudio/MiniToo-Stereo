package studio.jiayu.minitoo.stereopair;

import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Typeface;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.graphics.drawable.StateListDrawable;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;
import android.widget.TextView;

/** Shared view primitives; all active controls retain keyboard focus and touch feedback. */
final class PairViews {
    static final int PAGE=0xfff4f6fa, CARD=0xffffffff, NAVY=0xff172e55, INK=0xff152339,
            SOFT=0xff52637c, BLUE=0xff245ec8, ORANGE=0xffb94c12, WARN=0xffaa381c;
    static final int MATCH=ViewGroup.LayoutParams.MATCH_PARENT, WRAP=ViewGroup.LayoutParams.WRAP_CONTENT;
    final Context context;
    PairViews(Context c) { context=c; }
    int dp(int v) { return Math.round(v*context.getResources().getDisplayMetrics().density); }
    LinearLayout row(boolean vertical) {
        LinearLayout v=new LinearLayout(context);
        v.setOrientation(vertical?LinearLayout.VERTICAL:LinearLayout.HORIZONTAL);
        v.setGravity(vertical?Gravity.START:Gravity.CENTER_VERTICAL);
        return v;
    }
    TextView text(String s, int size, int color, boolean strong) {
        TextView t=new TextView(context);
        t.setText(s); t.setTextSize(size); t.setTextColor(color);
        if (strong) t.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        t.setIncludeFontPadding(false);
        t.setGravity(Gravity.CENTER_VERTICAL);
        return t;
    }
    GradientDrawable bg(int fill, int radius) {
        GradientDrawable d=new GradientDrawable(); d.setColor(fill); d.setCornerRadius(dp(radius)); return d;
    }
    void touch(View view, int color, int radius, View.OnClickListener click) {
        StateListDrawable states=new StateListDrawable();
        states.addState(new int[]{-android.R.attr.state_enabled}, bg(0xffe5eaf2,radius));
        GradientDrawable focus=bg(color,radius);
        focus.setStroke(dp(2),color==BLUE||color==NAVY ? 0xff94caff : BLUE);
        states.addState(new int[]{android.R.attr.state_focused}, focus);
        states.addState(new int[0],bg(color,radius));
        Drawable ripple=new RippleDrawable(ColorStateList.valueOf(color==NAVY?0x32ffffff:0x24245ec8),
                states,bg(CARD,radius));
        view.setBackground(ripple); view.setOnClickListener(click); view.setFocusable(true);
        view.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_YES);
    }
    TextView action(String label,int color,int fill,View.OnClickListener action) {
        TextView b=text(label,15,color,true); b.setPadding(dp(9),dp(10),dp(9),dp(10));
        b.setTextColor(new ColorStateList(new int[][]{new int[]{-android.R.attr.state_enabled},new int[0]},
                                          new int[]{0xff637087,color}));
        b.setGravity(Gravity.CENTER); b.setMinHeight(dp(48)); b.setMinWidth(dp(48));
        touch(b,fill,13,action);
        b.setAccessibilityDelegate(new View.AccessibilityDelegate(){
            @Override public void onInitializeAccessibilityNodeInfo(View host,android.view.accessibility.AccessibilityNodeInfo info) {
                super.onInitializeAccessibilityNodeInfo(host,info);
                info.setClassName(android.widget.Button.class.getName());
            }
        });
        return b;
    }
    void add(LinearLayout parent,View child,int margin) {
        LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(MATCH,WRAP);
        lp.topMargin=dp(margin); parent.addView(child,lp);
    }
    void flex(LinearLayout parent,View child) {
        parent.addView(child,new LinearLayout.LayoutParams(0,WRAP,1));
    }
    void gap(LinearLayout parent, int width) {
        View v=new View(context); v.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        parent.addView(v,new LinearLayout.LayoutParams(dp(width),1));
    }
    // Each large pixel character echoes the artwork that is sent to the 160×128 panel.
    static final class Glyph extends View {
        private final int side;
        private final Paint p=new Paint(Paint.ANTI_ALIAS_FLAG);
        private static final int[][] BITMAP={{16,16,16,16,16,16,31},{30,17,17,30,20,18,17}};
        Glyph(Context c,int s) {
            super(c); side=s; setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        }
        private void rect(Canvas c,int color,float l,float t,float r,float b,float radius){
            p.setColor(color); c.drawRoundRect(l,t,r,b,radius,radius,p);
        }
        @Override protected void onDraw(Canvas c) {
            float scale=Math.min(getWidth()/128f,getHeight()/106f);
            c.translate((getWidth()-128*scale)/2,(getHeight()-106*scale)/2);
            c.scale(scale,scale);
            if (side<2) {
                rect(c,0xffc3ccda,30,91,98,103,6);
                rect(c,0xffdae1eb,18,4,110,99,17);
                rect(c,0xff17243b,25,11,103,79,11);
                int color=side==0?0xff8fd3ff:0xffffb882;
                for (int i=0;i<7;i++) for(int j=0;j<5;j++) {
                    if ((BITMAP[side][i] & (16>>j))!=0)
                        rect(c,color,44+j*8,17+i*8,52+j*8,25+i*8,.5f);
                }
                rect(c,0xff74849b,31,87,59,90,1.5f);
                p.setColor(0xff62738e); c.drawCircle(94,88,4,p);
            } else if (side==2) {
                rect(c,0xff94b8e7,19,13,109,83,8);
                rect(c,0xff0d1e3b,23,17,105,79,5);
                int[] heights={12,25,44,21,10,18,35,23,12};
                for(int i=0;i<heights.length;i++) {
                    int h=heights[i];
                    rect(c,i<5?0xff8fd3ff:0xffffb882,31+i*7.5f,48-h*.5f,35.5f+i*7.5f,48+h*.5f,2);
                }
                rect(c,0xffd7e7ff,10,86,118,92,3);
            } else {
                p.setColor(BLUE); p.setStrokeWidth(6); p.setStrokeCap(Paint.Cap.ROUND);
                c.drawLine(30,38,97,38,p); c.drawLine(97,38,79,20,p);
                c.drawLine(98,68,31,68,p); c.drawLine(31,68,49,86,p);
            }
        }
    }
}
