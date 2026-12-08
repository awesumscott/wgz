package dev.wgz;

import android.app.Activity;
import android.graphics.Matrix;
import android.os.SystemClock;
import android.text.InputType;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.inputmethod.BaseInputConnection;
import android.view.inputmethod.CursorAnchorInfo;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;

/**
 * wgz's text input (docs/design/android.md, W5): a one-pixel view in a NativeActivity's window that the IME connects to while
 * text input is on. What the IME does to the connection goes to the native side (`android/text.zig`), each call stamped with the
 * connection's generation; the native side decides what becomes `text` and `preedit`. The view keeps no text of its own.
 *
 * Main thread only. Packaged only by an APK built with `text_input`.
 */
public final class TextInput extends View {
    /** The native host, or 0 once it is gone. */
    private long host;
    private boolean enabled;
    private float caretX, caretY, caretH;
    /** The IME asked for the caret whenever it moves (`requestCursorUpdates` with `CURSOR_UPDATE_MONITOR`). */
    private boolean monitor;
    private final InputMethodManager imm;

    static native int nativeConnect(long host);
    static native void nativeCompose(long host, int gen, String text, int newCursor);
    static native void nativeCommit(long host, int gen, String text);
    static native void nativeFinish(long host, int gen);
    static native void nativeSelect(long host, int gen, int start, int end);

    /** Adds the view to the activity's content. Called by the native host. */
    public TextInput(Activity activity, long host) {
        super(activity);
        this.host = host;
        imm = activity.getSystemService(InputMethodManager.class);
        setFocusable(true);
        setFocusableInTouchMode(true);
        activity.addContentView(this, new ViewGroup.LayoutParams(1, 1));
    }

    /** Turns text input on (focus, a new connection, the soft keyboard) or off, with the caret in window pixels. */
    public void enable(boolean on, float x, float y, float w, float h) {
        caretX = x;
        caretY = y;
        caretH = h;
        if (on != enabled) {
            enabled = on;
            if (on) requestFocus();
            imm.restartInput(this);
            if (on) imm.showSoftInput(this, 0);
            else imm.hideSoftInputFromWindow(getWindowToken(), 0);
        }
        if (on && monitor) sendCaret();
    }

    /** Makes the IME start over, forgetting its composition: the native side has ended it. */
    public void restart() {
        imm.restartInput(this);
    }

    /** The native host is going: nothing reaches it from now on. */
    public void detach() {
        host = 0;
    }

    @Override
    public boolean onCheckIsTextEditor() {
        return enabled;
    }

    @Override
    public InputConnection onCreateInputConnection(EditorInfo out) {
        if (!enabled || host == 0) return null;
        out.inputType = InputType.TYPE_CLASS_TEXT;
        out.imeOptions = EditorInfo.IME_ACTION_NONE | EditorInfo.IME_FLAG_NO_FULLSCREEN | EditorInfo.IME_FLAG_NO_EXTRACT_UI;
        out.initialSelStart = 0;
        out.initialSelEnd = 0;
        return new Connection(nativeConnect(host));
    }

    /** The caret to the IME: the insertion marker in window pixels, the matrix from the window to the screen. */
    private void sendCaret() {
        int[] at = new int[2];
        getRootView().getLocationOnScreen(at);
        Matrix m = new Matrix();
        m.setTranslate(at[0], at[1]);
        CursorAnchorInfo info = new CursorAnchorInfo.Builder()
                .setMatrix(m)
                .setSelectionRange(0, 0)
                .setInsertionMarkerLocation(caretX, caretY, caretY + caretH, caretY + caretH, CursorAnchorInfo.FLAG_HAS_VISIBLE_REGION)
                .build();
        imm.updateCursorAnchorInfo(this, info);
    }

    /** One connection; its calls reach the native side while it is the newest and the host is there. */
    private final class Connection extends BaseInputConnection {
        private final int gen;

        Connection(int gen) {
            super(TextInput.this, false);
            this.gen = gen;
        }

        @Override
        public boolean setComposingText(CharSequence text, int newCursorPosition) {
            if (host != 0) nativeCompose(host, gen, text.toString(), newCursorPosition);
            return true;
        }

        @Override
        public boolean commitText(CharSequence text, int newCursorPosition) {
            if (host != 0) nativeCommit(host, gen, text.toString());
            return true;
        }

        @Override
        public boolean finishComposingText() {
            if (host != 0) nativeFinish(host, gen);
            return true;
        }

        @Override
        public boolean setSelection(int start, int end) {
            if (host != 0) nativeSelect(host, gen, start, end);
            return true;
        }

        /** The view keeps no text, so deleting is the keys that would: Backspace before the caret, Delete after it. */
        @Override
        public boolean deleteSurroundingText(int before, int after) {
            for (int i = 0; i < before; i++) key(KeyEvent.KEYCODE_DEL);
            for (int i = 0; i < after; i++) key(KeyEvent.KEYCODE_FORWARD_DEL);
            return true;
        }

        @Override
        public boolean requestCursorUpdates(int mode) {
            monitor = (mode & InputConnection.CURSOR_UPDATE_MONITOR) != 0;
            if ((mode & InputConnection.CURSOR_UPDATE_IMMEDIATE) != 0) sendCaret();
            return true;
        }

        private void key(int code) {
            long now = SystemClock.uptimeMillis();
            int flags = KeyEvent.FLAG_SOFT_KEYBOARD | KeyEvent.FLAG_KEEP_TOUCH_MODE;
            sendKeyEvent(new KeyEvent(now, now, KeyEvent.ACTION_DOWN, code, 0, 0, KeyCharacterMap.VIRTUAL_KEYBOARD, 0, flags));
            sendKeyEvent(new KeyEvent(now, now, KeyEvent.ACTION_UP, code, 0, 0, KeyCharacterMap.VIRTUAL_KEYBOARD, 0, flags));
        }
    }
}
