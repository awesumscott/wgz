package dev.wgz.testime;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.graphics.Color;
import android.inputmethodservice.InputMethodService;
import android.util.Log;
import android.view.View;
import android.view.ViewGroup;
import android.view.inputmethod.CursorAnchorInfo;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;

/**
 * The test IME of test-android-window: an input method that does what a broadcast tells it to the editor it is connected to, and
 * logs what the editor tells it, under the tag wgz_testime.
 *
 * adb shell am broadcast -a dev.wgz.testime.OP -p dev.wgz.testime --es op OP [--es text HEX,HEX...] [--ei cursor N] [--ei n N]
 *
 * OP is compose (setComposingText(text, cursor), cursor 1 by default), commit (commitText), finish (finishComposingText),
 * delete (deleteSurroundingText(n, after), after an int extra, 0 by default), select (setSelection(n, cursor)), or stale (commitText through the connection the last
 * compose used, which the editor may have replaced since). Text is its code points in hex. Each op logs "op OP done".
 *
 * It logs "start type T" for each onStartInput, "shown" and "hidden" for its input view, and "caret X TOP BOTTOM" for each
 * cursor update (the insertion marker in screen pixels, rounded), which it asks for whenever its view shows.
 */
public final class TestIme extends InputMethodService {
    private static final String TAG = "wgz_testime";
    private InputConnection held;

    private final BroadcastReceiver receiver = new BroadcastReceiver() {
        @Override
        public void onReceive(Context context, Intent intent) {
            String op = intent.getStringExtra("op");
            String text = decode(intent.getStringExtra("text"));
            int cursor = intent.getIntExtra("cursor", 1);
            int n = intent.getIntExtra("n", 0);
            InputConnection ic = getCurrentInputConnection();
            if (ic == null && !"stale".equals(op)) {
                Log.i(TAG, "op " + op + " no connection");
                return;
            }
            switch (op) {
                case "compose":
                    held = ic;
                    ic.setComposingText(text, cursor);
                    break;
                case "commit":
                    ic.commitText(text, 1);
                    break;
                case "finish":
                    ic.finishComposingText();
                    break;
                case "delete":
                    ic.deleteSurroundingText(n, intent.getIntExtra("after", 0));
                    break;
                case "select":
                    ic.setSelection(n, cursor);
                    break;
                case "stale":
                    if (held != null) held.commitText(text, 1);
                    break;
                default:
                    Log.i(TAG, "op " + op + " unknown");
                    return;
            }
            Log.i(TAG, "op " + op + " done");
        }
    };

    private static String decode(String hex) {
        StringBuilder sb = new StringBuilder();
        if (hex == null || hex.isEmpty()) return "";
        for (String cp : hex.split(",")) sb.appendCodePoint(Integer.parseInt(cp, 16));
        return sb.toString();
    }

    @Override
    public void onCreate() {
        super.onCreate();
        registerReceiver(receiver, new IntentFilter("dev.wgz.testime.OP"), Context.RECEIVER_EXPORTED);
    }

    @Override
    public void onDestroy() {
        unregisterReceiver(receiver);
        super.onDestroy();
    }

    @Override
    public View onCreateInputView() {
        View v = new View(this);
        v.setBackgroundColor(Color.DKGRAY);
        v.setLayoutParams(new ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 200));
        return v;
    }

    /** Shown even with a hardware keyboard, as the emulator has. */
    @Override
    public boolean onEvaluateInputViewShown() {
        return true;
    }

    @Override
    public boolean onEvaluateFullscreenMode() {
        return false;
    }

    @Override
    public void onStartInput(EditorInfo info, boolean restarting) {
        super.onStartInput(info, restarting);
        Log.i(TAG, "start type " + info.inputType);
    }

    @Override
    public void onStartInputView(EditorInfo info, boolean restarting) {
        super.onStartInputView(info, restarting);
        Log.i(TAG, "shown");
        InputConnection ic = getCurrentInputConnection();
        if (ic != null) ic.requestCursorUpdates(InputConnection.CURSOR_UPDATE_IMMEDIATE | InputConnection.CURSOR_UPDATE_MONITOR);
    }

    @Override
    public void onFinishInputView(boolean finishing) {
        super.onFinishInputView(finishing);
        Log.i(TAG, "hidden");
    }

    @Override
    public void onUpdateCursorAnchorInfo(CursorAnchorInfo info) {
        float[] p = { info.getInsertionMarkerHorizontal(), info.getInsertionMarkerTop(), info.getInsertionMarkerHorizontal(), info.getInsertionMarkerBottom() };
        info.getMatrix().mapPoints(p);
        Log.i(TAG, "caret " + Math.round(p[0]) + " " + Math.round(p[1]) + " " + Math.round(p[3]));
    }
}
