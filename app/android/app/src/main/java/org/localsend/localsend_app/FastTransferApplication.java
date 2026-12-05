package org.localsend.localsend_app;

import android.app.Activity;
import android.app.Application;
import android.net.wifi.WifiManager;
import android.os.Bundle;

public final class FastTransferApplication extends Application implements Application.ActivityLifecycleCallbacks {
    private static FastTransferApplication app;
    private static final String CHAT_CHANNEL = "yanyi_chat";
    private static final java.util.concurrent.atomic.AtomicInteger sequence = new java.util.concurrent.atomic.AtomicInteger();

    public static boolean deleteReceivedDocument(String location) throws java.io.FileNotFoundException {
        android.net.Uri uri = android.net.Uri.parse(location);
        if (app == null || !"content".equals(uri.getScheme())) return false;
        android.content.ContentResolver resolver = app.getContentResolver();
        String type = resolver.getType(uri);
        if (type == null || android.provider.DocumentsContract.Document.MIME_TYPE_DIR.equals(type)) return false;
        if (android.provider.DocumentsContract.isDocumentUri(app, uri)) {
            return android.provider.DocumentsContract.deleteDocument(resolver, uri);
        }
        if ("media".equals(uri.getAuthority()) && uri.getLastPathSegment() != null
                && uri.getLastPathSegment().matches("[0-9]+") && type.startsWith("vnd.android.cursor.dir/") == false) {
            return resolver.delete(uri, null, null) == 1;
        }
        return false;
    }

    public static boolean postChatNotification(String sender, String preview) {
        if (app == null) return false;
        android.app.NotificationManager manager = app.getSystemService(android.app.NotificationManager.class);
        if (manager == null || (android.os.Build.VERSION.SDK_INT >= 24 && !manager.areNotificationsEnabled())) return false;
        android.app.Notification.Builder notice;
        if (android.os.Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(new android.app.NotificationChannel(CHAT_CHANNEL, "聊天消息", android.app.NotificationManager.IMPORTANCE_HIGH));
            notice = new android.app.Notification.Builder(app, CHAT_CHANNEL);
        } else {
            notice = new android.app.Notification.Builder(app).setPriority(android.app.Notification.PRIORITY_HIGH).setDefaults(android.app.Notification.DEFAULT_ALL);
        }
        android.content.Intent launch = app.getPackageManager().getLaunchIntentForPackage(app.getPackageName());
        if (launch != null) notice.setContentIntent(android.app.PendingIntent.getActivity(app, 0, launch,
            android.app.PendingIntent.FLAG_UPDATE_CURRENT | android.app.PendingIntent.FLAG_IMMUTABLE));
        manager.notify(sequence.incrementAndGet(), notice.setSmallIcon(app.getApplicationInfo().icon)
            .setContentTitle(sender).setContentText(preview).setCategory(android.app.Notification.CATEGORY_MESSAGE)
            .setVisibility(android.app.Notification.VISIBILITY_PRIVATE).setAutoCancel(true).build());
        return true;
    }

    private WifiManager.MulticastLock multicast;
    private int visible;

    @Override public void onCreate() {
        super.onCreate();
        app = this;
        registerActivityLifecycleCallbacks(this);
    }

    @Override public void onActivityStarted(Activity activity) {
        if (++visible != 1) return;
        WifiManager wifi = (WifiManager) getApplicationContext().getSystemService(WIFI_SERVICE);
        if (wifi == null) return;
        try {
            multicast = wifi.createMulticastLock("yanyi-discovery");
            multicast.acquire();
        } catch (SecurityException ignored) {
            multicast = null;
        }
    }

    @Override public void onActivityStopped(Activity activity) {
        if (--visible == 0 && multicast != null) {
            if (multicast.isHeld()) multicast.release();
            multicast = null;
        }
    }

    @Override public void onActivityCreated(Activity activity, Bundle state) {}
    @Override public void onActivityResumed(Activity activity) {
        if (android.os.Build.VERSION.SDK_INT >= 33 && activity.getClass().getName().endsWith(".MainActivity")
                && checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            android.content.SharedPreferences prefs = getSharedPreferences("chat_alerts", MODE_PRIVATE);
            if (!prefs.getBoolean("asked", false)) {
                prefs.edit().putBoolean("asked", true).apply();
                activity.requestPermissions(new String[]{android.Manifest.permission.POST_NOTIFICATIONS}, 7021);
            }
        }
    }
    @Override public void onActivityPaused(Activity activity) {}
    @Override public void onActivitySaveInstanceState(Activity activity, Bundle state) {}
    @Override public void onActivityDestroyed(Activity activity) {}
}
