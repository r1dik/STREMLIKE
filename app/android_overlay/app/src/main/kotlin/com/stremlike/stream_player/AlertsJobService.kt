package com.stremlike.stream_player

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/** Shows notifications (used by the app and by the background check). */
object Notifier {
    private const val CHANNEL_ID = "main"

    fun show(ctx: Context, id: Int, title: String, body: String, payload: String?) {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Stream Player", NotificationManager.IMPORTANCE_DEFAULT)
            )
        }
        val open = Intent(ctx, MainActivity::class.java)
        open.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        if (payload != null) open.putExtra("payload", payload)
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0)
        val pi = PendingIntent.getActivity(ctx, id, open, flags)
        val b = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(ctx, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(ctx)
        }
        b.setSmallIcon(ctx.applicationInfo.icon)
            .setContentTitle(title)
            .setContentText(body)
            .setContentIntent(pi)
            .setAutoCancel(true)
        nm.notify(id, b.build())
    }
}

/**
 * New-episode alerts while the app is closed: every few hours Android runs
 * this, it asks your server which followed shows have new episodes, and
 * shows a notification for ones it hasn't mentioned before.
 */
class AlertsJobService : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        Thread {
            try {
                check(applicationContext)
            } catch (_: Exception) {
                // server unreachable etc.: try again next time
            }
            jobFinished(params, false)
        }.start()
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean = true

    companion object {
        private const val PERIODIC_ID = 4711
        private const val NOW_ID = 4712
        private const val PREFS = "alerts"

        /** Saves where to ask, and turns the background check on or off. */
        fun configure(ctx: Context, enabled: Boolean, url: String, token: String, profile: Int, key: String) {
            val p = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val changed = p.getString("url", "") != url || p.getInt("profile", 1) != profile
            val e = p.edit()
                .putBoolean("enabled", enabled)
                .putString("url", url.trimEnd('/'))
                .putString("token", token)
                .putInt("profile", profile)
                .putString("key", key)
            // Different server or profile: start fresh without a flood of alerts.
            if (changed) e.remove("seen").putBoolean("initialized", false)
            e.apply()
            val js = ctx.getSystemService(JobScheduler::class.java)
            if (!enabled || url.isBlank()) {
                js.cancel(PERIODIC_ID)
                return
            }
            if (js.allPendingJobs.none { it.id == PERIODIC_ID }) {
                js.schedule(
                    JobInfo.Builder(PERIODIC_ID, ComponentName(ctx, AlertsJobService::class.java))
                        .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                        .setPeriodic(3 * 60 * 60 * 1000L)
                        .setPersisted(true)
                        .build()
                )
            }
        }

        /** Check soon (when the app opens). */
        fun checkSoon(ctx: Context) {
            val js = ctx.getSystemService(JobScheduler::class.java)
            js.schedule(
                JobInfo.Builder(NOW_ID, ComponentName(ctx, AlertsJobService::class.java))
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                    .setMinimumLatency(15_000)
                    .setOverrideDeadline(120_000)
                    .build()
            )
        }

        fun check(ctx: Context) {
            val p = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            if (!p.getBoolean("enabled", false)) return
            val url = p.getString("url", "") ?: ""
            val token = p.getString("token", "") ?: ""
            val profile = p.getInt("profile", 1)
            if (url.isBlank() || token.isBlank()) return

            val conn = URL("$url/alerts/new-episodes?days=3").openConnection() as HttpURLConnection
            conn.connectTimeout = 20_000
            conn.readTimeout = 60_000
            conn.setRequestProperty("Authorization", "Bearer $token")
            if (profile != 1) conn.setRequestProperty("X-Profile", profile.toString())
            val key = p.getString("key", "") ?: ""
            if (key.isNotEmpty()) conn.setRequestProperty("X-Profile-Key", key)
            val eps: JSONArray
            try {
                if (conn.responseCode != 200) return
                eps = JSONArray(conn.inputStream.bufferedReader().readText())
            } finally {
                conn.disconnect()
            }

            val seen = (p.getStringSet("seen", emptySet()) ?: emptySet()).toMutableSet()
            val fresh = mutableListOf<JSONObject>()
            for (i in 0 until eps.length()) {
                val e = eps.getJSONObject(i)
                if (seen.add(e.getString("video_id"))) fresh.add(e)
            }
            if (seen.size > 1000) {
                seen.clear()
                for (i in 0 until eps.length()) seen.add(eps.getJSONObject(i).getString("video_id"))
            }
            val first = !p.getBoolean("initialized", false)
            p.edit().putStringSet("seen", seen).putBoolean("initialized", true).apply()
            // First check: remember what's already out without announcing it all.
            if (first || fresh.isEmpty()) return

            if (fresh.size > 3) {
                val names = fresh.map { it.optString("name") }.distinct().take(4).joinToString(", ")
                Notifier.show(ctx, 1000, "${fresh.size} new episodes", names, null)
                return
            }
            for (e in fresh) {
                val s = e.optInt("season", 0)
                val n = e.optInt("episode", 0)
                val label = if (s > 0 && n > 0) "S${s}E$n" else ""
                Notifier.show(
                    ctx,
                    e.getString("video_id").hashCode() and 0x7fffffff,
                    "${e.optString("name")} - new episode",
                    "$label  ${e.optString("title")}".trim(),
                    "ep|${e.optString("type", "series")}|${e.getString("meta_id")}|${e.getString("video_id")}",
                )
            }
        }
    }
}
