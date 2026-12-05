package org.localsend.localsend_app;

import android.app.Activity;
import android.content.ClipData;
import android.content.Intent;
import android.content.pm.ProviderInfo;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.provider.OpenableColumns;
import android.view.Gravity;
import android.widget.TextView;
import android.widget.Toast;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.UUID;

/** Consume transient URI grants while we own the incoming Android share intent. */
public final class ExternalShareActivity extends Activity {
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        Intent incoming = getIntent();
        if (!Intent.ACTION_SEND.equals(incoming.getAction()) && !Intent.ACTION_SEND_MULTIPLE.equals(incoming.getAction())
                && !(Intent.ACTION_VIEW.equals(incoming.getAction()) && incoming.getData() != null)) {
            finish();
            return;
        }
        TextView progress = new TextView(this);
        progress.setText("正在读取分享内容…");
        progress.setGravity(Gravity.CENTER);
        setContentView(progress);
        new Thread(() -> stage(incoming), "share-import").start();
    }

    private void stage(Intent intent) {
        String id = UUID.randomUUID().toString();
        File draft = new File(new File(getFilesDir(), "yanyi-incoming"), id);
        try {
            if (!draft.mkdirs()) throw new IOException();
            LinkedHashSet<Uri> uris = new LinkedHashSet<>();
            if (Intent.ACTION_VIEW.equals(intent.getAction())) {
                uris.add(intent.getData());
            } else if (Intent.ACTION_SEND_MULTIPLE.equals(intent.getAction())) {
                ArrayList<Uri> streams = intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
                if (streams != null) uris.addAll(streams);
            } else {
                Uri stream = intent.getParcelableExtra(Intent.EXTRA_STREAM);
                if (stream != null) uris.add(stream);
            }
            CharSequence text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT);
            ClipData clip = intent.getClipData();
            if (clip != null) {
                for (int i = 0; i < clip.getItemCount(); i++) {
                    ClipData.Item item = clip.getItemAt(i);
                    if (item.getUri() != null) uris.add(item.getUri());
                    if (text == null && item.getText() != null) text = item.getText();
                }
            }
            JSONObject manifest = new JSONObject();
            manifest.put("text", text == null ? "" : text.toString());
            JSONArray files = new JSONArray();
            for (Uri uri : uris) {
                if (isFinishing() || isDestroyed()) throw new IOException();
                String index = Integer.toString(files.length());
                String name = displayName(uri, index);
                try (InputStream in = openShared(uri); FileOutputStream out = new FileOutputStream(new File(draft, index))) {
                    if (in == null) throw new IOException();
                    byte[] buffer = new byte[65536];
                    int read;
                    while ((read = in.read(buffer)) != -1) out.write(buffer, 0, read);
                }
                files.put(name);
            }
            if (files.length() == 0 && (text == null || text.toString().trim().isEmpty())) throw new IOException();
            manifest.put("files", files);
            try (FileOutputStream out = new FileOutputStream(new File(draft, "share.json"))) {
                out.write(manifest.toString().getBytes(StandardCharsets.UTF_8));
            }
            runOnUiThread(() -> {
                if (isFinishing() || isDestroyed()) { discard(draft); return; }
                Intent next = new Intent(Intent.ACTION_SEND);
                next.setClassName(this, getPackageName() + ".MainActivity");
                next.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                next.setType("text/plain");
                next.putExtra(Intent.EXTRA_TEXT, "yanyi-local-share:" + id);
                startActivity(next);
                finish();
            });
        } catch (Exception e) {
            discard(draft);
            runOnUiThread(() -> {
                if (!isDestroyed()) Toast.makeText(this, "无法读取分享内容，请从来源应用重新分享", Toast.LENGTH_LONG).show();
                finish();
            });
        }
    }

    private InputStream openShared(Uri uri) throws IOException {
        if ("content".equals(uri.getScheme())) {
            ProviderInfo provider = getPackageManager().resolveContentProvider(uri.getAuthority(), 0);
            if (provider != null && getPackageName().equals(provider.packageName)) throw new IOException();
            return getContentResolver().openInputStream(uri);
        }
        if ("file".equals(uri.getScheme()) && uri.getPath() != null) {
            File file = new File(uri.getPath()).getCanonicalFile();
            String path = file.getPath();
            if (path.startsWith("/storage/") || path.startsWith("/mnt/media_rw/")) return new FileInputStream(file);
        }
        throw new IOException();
    }

    private String displayName(Uri uri, String index) {
        if ("content".equals(uri.getScheme())) {
            try (Cursor cursor = getContentResolver().query(uri, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
                if (cursor != null && cursor.moveToFirst() && !cursor.isNull(0)) {
                    String name = cursor.getString(0);
                    if (name != null && !name.trim().isEmpty()) return new File(name).getName();
                }
            } catch (RuntimeException ignored) { }
        }
        String last = uri.getLastPathSegment();
        return last == null || last.isEmpty() ? "附件-" + index : new File(last).getName();
    }

    private static void discard(File dir) {
        File[] files = dir.listFiles();
        if (files != null) for (File file : files) file.delete();
        dir.delete();
    }
}
