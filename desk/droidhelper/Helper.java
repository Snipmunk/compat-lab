package lab.desk;

import android.accessibilityservice.AccessibilityServiceInfo;
import android.app.Instrumentation;
import android.app.UiAutomation;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.graphics.Rect;
import android.net.LocalServerSocket;
import android.net.LocalSocket;
import android.os.Build;
import android.os.Bundle;
import android.os.SystemClock;
import android.view.InputDevice;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.accessibility.AccessibilityWindowInfo;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;

/**
 * Eyes and hands on the device that do not disturb accessibility services: a UiAutomation connected with
 * FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES (a plain `uiautomator dump` unbinds them while it runs).
 * One JSON request per connection on the abstract socket "labdesk".
 */
public class Helper extends Instrumentation {
    private UiAutomation ui;

    @Override public void onCreate(Bundle arguments) {
        super.onCreate(arguments);
        start();
    }

    @Override public void onStart() {
        try {
            ui = getUiAutomation(UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES);
            AccessibilityServiceInfo info = ui.getServiceInfo();
            info.flags |= AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
                | AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS | AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS;
            ui.setServiceInfo(info);
            LocalServerSocket server = new LocalServerSocket("labdesk");
            while (true) {
                LocalSocket socket = server.accept();
                new Thread(() -> serve(socket)).start();
            }
        } catch (Exception error) {
            Bundle result = new Bundle();
            result.putString("error", error.toString());
            finish(1, result);
        }
    }

    private void serve(LocalSocket socket) {
        try (LocalSocket s = socket) {
            BufferedReader in = new BufferedReader(new InputStreamReader(s.getInputStream(), StandardCharsets.UTF_8));
            JSONObject request = new JSONObject(in.readLine());
            JSONObject answer;
            try {
                answer = handle(request);
            } catch (Exception error) {
                answer = new JSONObject().put("error", error.toString());
            }
            OutputStream out = s.getOutputStream();
            out.write((answer.toString() + "\n").getBytes(StandardCharsets.UTF_8));
            out.flush();
        } catch (Exception ignored) {
        }
    }

    private synchronized JSONObject handle(JSONObject q) throws Exception {
        JSONObject a = new JSONObject();
        switch (q.getString("do")) {
            case "ping": return a.put("ok", true);
            case "windows": return a.put("windows", windows(false));
            case "nodes": return a.put("windows", windows(true));
            case "focus": return focus();
            case "touch": touch(q.getJSONArray("points"), q.optInt("ms", 30)); return a;
            case "key": key(q.getInt("code"), q.optInt("meta", 0), q.optInt("hold", 0)); return a;
            case "text": return text(q.getString("text"), q.optInt("delay", 0));
            case "clip": return clip(q.has("set") ? q.getString("set") : null);
            default: throw new IllegalArgumentException("unknown " + q.getString("do"));
        }
    }

    /** UiAutomation caches window trees and may answer with the screen before last: drop the cache before reading. */
    private void fresh() {
        if (Build.VERSION.SDK_INT >= 34) ui.clearCache();
        else ui.setServiceInfo(ui.getServiceInfo());
    }

    private JSONArray windows(boolean nodes) throws Exception {
        fresh();
        JSONArray list = new JSONArray();
        for (AccessibilityWindowInfo window : ui.getWindows()) {
            Rect bounds = new Rect();
            window.getBoundsInScreen(bounds);
            AccessibilityNodeInfo root = window.getRoot();
            JSONObject w = new JSONObject().put("type", window.getType()).put("layer", window.getLayer())
                .put("title", window.getTitle() == null ? "" : window.getTitle().toString())
                .put("focused", window.isFocused()).put("active", window.isActive()).put("bounds", rect(bounds))
                .put("pkg", root == null || root.getPackageName() == null ? "" : root.getPackageName().toString());
            if (nodes) {
                JSONArray found = new JSONArray();
                if (root != null) walk(root, found, 0);
                w.put("nodes", found);
            }
            list.put(w);
        }
        return list;
    }

    private void walk(AccessibilityNodeInfo node, JSONArray out, int depth) throws Exception {
        if (depth > 60 || out.length() > 1500) return;
        if (node.isVisibleToUser() && (node.getText() != null || node.getContentDescription() != null
                || node.getHintText() != null || node.isClickable() || node.isEditable() || node.isCheckable()))
            out.put(describe(node));
        for (int i = 0; i < node.getChildCount(); i++) {
            AccessibilityNodeInfo child = node.getChild(i);
            if (child != null) walk(child, out, depth + 1);
        }
    }

    private static JSONArray rect(Rect r) {
        return new JSONArray().put(r.left).put(r.top).put(r.right).put(r.bottom);
    }

    private static JSONObject describe(AccessibilityNodeInfo n) throws Exception {
        Rect bounds = new Rect();
        n.getBoundsInScreen(bounds);
        JSONObject o = new JSONObject().put("bounds", rect(bounds)).put("class", String.valueOf(n.getClassName()));
        if (n.getText() != null) o.put("text", n.getText().toString());
        if (n.getContentDescription() != null) o.put("desc", n.getContentDescription().toString());
        if (n.getHintText() != null) o.put("hint", n.getHintText().toString());
        if (n.getViewIdResourceName() != null) o.put("id", n.getViewIdResourceName());
        if (n.isClickable()) o.put("clickable", true);
        if (n.isFocused()) o.put("focused", true);
        if (n.isEditable()) o.put("editable", true);
        if (n.isCheckable()) o.put("checked", n.isChecked());
        if (n.isSelected()) o.put("selected", true);
        if (!n.isEnabled()) o.put("disabled", true);
        return o;
    }

    private JSONObject focus() throws Exception {
        fresh();
        AccessibilityNodeInfo node = ui.findFocus(AccessibilityNodeInfo.FOCUS_INPUT);
        if (node == null) for (AccessibilityWindowInfo window : ui.getWindows()) {
            AccessibilityNodeInfo root = window.getRoot();
            if (root != null && (node = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)) != null) break;
        }
        if (node == null) return new JSONObject().put("role", JSONObject.NULL);
        node.refresh();
        JSONObject o = describe(node).put("role", String.valueOf(node.getClassName()))
            .put("pkg", String.valueOf(node.getPackageName())).put("password", node.isPassword())
            .put("selection", new JSONArray().put(node.getTextSelectionStart()).put(node.getTextSelectionEnd()));
        boolean hintShown = node.isShowingHintText();
        o.put("text", hintShown || node.getText() == null ? "" : node.getText().toString());
        return o;
    }

    private void touch(JSONArray points, int ms) throws Exception {
        long down = SystemClock.uptimeMillis();
        float x = (float) points.getJSONArray(0).getDouble(0), y = (float) points.getJSONArray(0).getDouble(1);
        motion(down, MotionEvent.ACTION_DOWN, x, y);
        int steps = points.length() > 1 ? Math.max(2, ms / 16) : 1;
        for (int i = 1; i <= steps; i++) {
            SystemClock.sleep(Math.max(1, ms / steps));
            if (points.length() > 1) {
                JSONArray to = points.getJSONArray(1);
                float nx = x + ((float) to.getDouble(0) - x) * i / steps, ny = y + ((float) to.getDouble(1) - y) * i / steps;
                motion(down, MotionEvent.ACTION_MOVE, nx, ny);
            }
        }
        JSONArray last = points.getJSONArray(points.length() - 1);
        motion(down, MotionEvent.ACTION_UP, (float) last.getDouble(0), (float) last.getDouble(1));
    }

    private void motion(long down, int action, float x, float y) {
        // A finger, not an unknown tool: lists with item selection (the system file picker) ignore the latter.
        MotionEvent.PointerProperties finger = new MotionEvent.PointerProperties();
        finger.id = 0;  // the constructor leaves it at -1, which the input system rejects
        finger.toolType = MotionEvent.TOOL_TYPE_FINGER;
        MotionEvent.PointerCoords at = new MotionEvent.PointerCoords();
        at.x = x;
        at.y = y;
        at.pressure = action == MotionEvent.ACTION_UP ? 0 : 1;
        at.size = 1;
        MotionEvent event = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, 1,
            new MotionEvent.PointerProperties[] {finger}, new MotionEvent.PointerCoords[] {at}, 0, 0, 1, 1, 0, 0,
            InputDevice.SOURCE_TOUCHSCREEN, 0);
        ui.injectInputEvent(event, true);
        event.recycle();
    }

    private void key(int code, int meta, int hold) {
        long down = SystemClock.uptimeMillis();
        ui.injectInputEvent(new KeyEvent(down, down, KeyEvent.ACTION_DOWN, code, 0, meta, KeyCharacterMap.VIRTUAL_KEYBOARD,
            0, 0, InputDevice.SOURCE_KEYBOARD), true);
        if (hold > 0) SystemClock.sleep(hold);
        ui.injectInputEvent(new KeyEvent(down, SystemClock.uptimeMillis(), KeyEvent.ACTION_UP, code, 0, meta,
            KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD), true);
    }

    /** Key events as a plugged-in US keyboard would send them; characters it has no key for are reported, not typed. */
    private JSONObject text(String value, int delay) throws Exception {
        KeyCharacterMap map = KeyCharacterMap.load(KeyCharacterMap.VIRTUAL_KEYBOARD);
        String missing = "";
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            KeyEvent[] events = c == '\n' ? null : map.getEvents(new char[] {c});
            if (c == '\n') key(KeyEvent.KEYCODE_ENTER, 0, 0);
            else if (events == null) missing += c;
            else for (KeyEvent event : events) {
                long now = SystemClock.uptimeMillis();
                ui.injectInputEvent(new KeyEvent(now, now, event.getAction(), event.getKeyCode(), 0, event.getMetaState(),
                    KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD), true);
            }
            if (delay > 0) SystemClock.sleep(delay);
        }
        return new JSONObject().put("missing", missing);
    }

    private JSONObject clip(String set) throws Exception {
        JSONObject answer = new JSONObject();
        ui.adoptShellPermissionIdentity("android.permission.READ_CLIPBOARD_IN_BACKGROUND");
        try {
            runOnMainSync(() -> {
                try {
                    ClipboardManager board = (ClipboardManager) getContext().getSystemService(Context.CLIPBOARD_SERVICE);
                    if (set != null) {
                        board.setPrimaryClip(ClipData.newPlainText("desk", set));
                        answer.put("set", set.length());
                        return;
                    }
                    ClipData data = board.getPrimaryClip();
                    answer.put("text", data == null || data.getItemCount() == 0 ? JSONObject.NULL
                        : String.valueOf(data.getItemAt(0).coerceToText(getContext())));
                } catch (Exception error) {
                    throw new RuntimeException(error);
                }
            });
        } finally {
            ui.dropShellPermissionIdentity();
        }
        return answer;
    }
}
