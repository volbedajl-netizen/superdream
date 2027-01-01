package org.personal.gameconsole.android;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.view.View;

/** Classic surface. Future enhancement renderers can consume the read-only core view instead. */
final class GameScreen extends View {
    private final Paint paint = new Paint();
    private Bitmap frame;
    private final RectF bounds = new RectF();
    GameScreen(Context c) {
        super(c);
        setContentDescription("Game display");
        paint.setFilterBitmap(false);
        setBackgroundColor(Color.rgb(5, 12, 15));
    }
    void configure(int w, int h) {
        if (frame != null) frame.recycle();
        frame = w > 0 && h > 0 ? Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888) : null;
        invalidate();
    }
    void show(int[] pixels) {
        if (frame == null || pixels == null || pixels.length != frame.getWidth()*frame.getHeight()) return;
        frame.setPixels(pixels, 0, frame.getWidth(), 0, 0, frame.getWidth(), frame.getHeight());
        invalidate();
    }
    @Override protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        if (frame == null) {
            paint.setColor(0xffa2bbb8);
            paint.setTextAlign(Paint.Align.CENTER);
            paint.setTextSize(17*getResources().getDisplayMetrics().scaledDensity);
            canvas.drawText("Import a Game Boy cartridge", getWidth()/2f, getHeight()/2f, paint);
            return;
        }
        float scale = Math.min((float)getWidth()/frame.getWidth(), (float)getHeight()/frame.getHeight());
        float w = scale*frame.getWidth(), h = scale*frame.getHeight();
        bounds.set((getWidth()-w)/2, (getHeight()-h)/2, (getWidth()+w)/2, (getHeight()+h)/2);
        canvas.drawBitmap(frame, null, bounds, paint);
    }
}
