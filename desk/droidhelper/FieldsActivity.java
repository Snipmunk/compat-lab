package lab.desk;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.text.InputType;
import android.view.inputmethod.InputMethodManager;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

/** Plain native input fields for quick proofs: am start -n lab.desk/.FieldsActivity --es field plain [--ez clear true] */
public class FieldsActivity extends Activity {
    private static final String[] NAMES = {"plain", "sentences", "multiline", "email", "password", "number", "search"};
    private static final int TEXT = InputType.TYPE_CLASS_TEXT;
    private static final int[] TYPES = {TEXT,
        TEXT | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES | InputType.TYPE_TEXT_FLAG_AUTO_CORRECT,
        TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES | InputType.TYPE_TEXT_FLAG_AUTO_CORRECT,
        TEXT | InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS, TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD,
        InputType.TYPE_CLASS_NUMBER, TEXT | InputType.TYPE_TEXT_VARIATION_FILTER};
    private final EditText[] fields = new EditText[NAMES.length];

    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        LinearLayout column = new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        column.setPadding(32, 16, 32, 16);
        for (int i = 0; i < NAMES.length; i++) {
            TextView label = new TextView(this);
            label.setText(NAMES[i]);
            column.addView(label);
            EditText field = new EditText(this);
            field.setInputType(TYPES[i]);
            field.setContentDescription(null);
            field.setHint("feld-" + NAMES[i]);
            field.setId(1000 + i);
            column.addView(field);
            fields[i] = field;
        }
        ScrollView scroll = new ScrollView(this);
        scroll.addView(column);
        scroll.setFitsSystemWindows(true);
        setContentView(scroll);
        apply(getIntent());
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        apply(intent);
    }

    private void apply(Intent intent) {
        if (intent.getBooleanExtra("clear", false)) for (EditText field : fields) field.getText().clear();
        String wanted = intent.getStringExtra("field");
        for (int i = 0; i < NAMES.length; i++) if (NAMES[i].equals(wanted == null ? "plain" : wanted)) {
            EditText field = fields[i];
            field.requestFocus();
            field.postDelayed(() -> ((InputMethodManager) getSystemService(INPUT_METHOD_SERVICE)).showSoftInput(field, 0), 300);
        }
    }
}
