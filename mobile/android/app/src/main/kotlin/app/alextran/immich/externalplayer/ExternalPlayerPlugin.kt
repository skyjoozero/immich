package app.alextran.immich.externalplayer

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.MediaStore
import android.util.Log
import androidx.core.content.FileProvider
import app.alextran.immich.MainActivity
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private const val TAG = "ExternalPlayerPlugin"
private const val FALLBACK_MIME_TYPE = "video/*"
private const val FILE_PROVIDER_SUFFIX = ".external_player"

/** Hands a video over to the video player app of the device with an ACTION_VIEW intent. */
class ExternalPlayerPlugin : FlutterPlugin, ActivityAware, ExternalPlayerHostApi {
  private var context: Context? = null
  private var activity: Activity? = null
  private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    context = binding.applicationContext
    ExternalPlayerHostApi.setUp(binding.binaryMessenger, this)
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    ExternalPlayerHostApi.setUp(binding.binaryMessenger, null)
    ioScope.cancel()
    context = null
  }

  override fun onAttachedToActivity(binding: ActivityPluginBinding) {
    activity = binding.activity
  }

  override fun onDetachedFromActivityForConfigChanges() {
    activity = null
  }

  override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
    activity = binding.activity
  }

  override fun onDetachedFromActivity() {
    activity = null
  }

  override fun openLocalVideo(localAssetId: String): ExternalPlayerOpenResult {
    val ctx = context ?: throw FlutterError("NO_CONTEXT", "The plugin is not attached to an engine", null)
    val id = localAssetId.toLongOrNull() ?: return ExternalPlayerOpenResult.NOT_FOUND
    val uri = ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id)
    if (!exists(ctx, uri)) {
      return ExternalPlayerOpenResult.NOT_FOUND
    }
    return open(ctx, uri)
  }

  override fun openVideoFile(path: String): ExternalPlayerOpenResult {
    val ctx = context ?: throw FlutterError("NO_CONTEXT", "The plugin is not attached to an engine", null)
    val file = File(path)
    if (!file.isFile) {
      return ExternalPlayerOpenResult.NOT_FOUND
    }

    val uri = try {
      FileProvider.getUriForFile(ctx, ctx.packageName + FILE_PROVIDER_SUFFIX, file)
    } catch (e: IllegalArgumentException) {
      // Only the folder listed in res/xml/external_player_paths.xml is shared
      throw FlutterError("INVALID_PATH", "The file is outside of the external player cache", null)
    }
    return open(ctx, uri)
  }

  override fun openVideoStream(
    url: String,
    displayName: String,
    callback: (Result<ExternalPlayerOpenResult>) -> Unit,
  ) {
    val ctx = context
    if (ctx == null) {
      callback(Result.failure(FlutterError("NO_CONTEXT", "The plugin is not attached to an engine", null)))
      return
    }

    ioScope.launch {
      val result = runCatching {
        val stream = ExternalPlayerStreams.probe(url, displayName)
        if (stream == null) {
          ExternalPlayerOpenResult.UNSUPPORTED
        } else {
          val uri = ExternalPlayerStreams.register(ctx, stream)
          withContext(Dispatchers.Main) { open(ctx, uri) }
        }
      }
      withContext(Dispatchers.Main) { callback(result) }
    }
  }

  private fun isImmich(ctx: Context, activity: ActivityInfo): Boolean =
    activity.packageName == ctx.packageName || activity.name == MainActivity::class.java.name

  private fun exists(ctx: Context, uri: Uri): Boolean {
    return try {
      ctx.contentResolver
        .query(uri, arrayOf(MediaStore.MediaColumns._ID), null, null, null)
        ?.use { cursor -> cursor.moveToFirst() } ?: false
    } catch (e: Exception) {
      Log.w(TAG, "Failed to look up $uri", e)
      false
    }
  }

  private fun open(ctx: Context, uri: Uri): ExternalPlayerOpenResult {
    val mimeType = ctx.contentResolver.getType(uri)?.takeIf { it.startsWith("video/") } ?: FALLBACK_MIME_TYPE
    val view = Intent(Intent.ACTION_VIEW).apply {
      setDataAndType(uri, mimeType)
      addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }

    // Immich can view videos itself, so it has to be left out of the candidates. That goes for every
    // installed build of it (release, debug, a fork with its own application id), they share the activity.
    // The <queries> entry in the manifest makes the other players visible on Android 11+.
    val packageManager = ctx.packageManager
    @Suppress("DEPRECATION")
    val handlers = packageManager.queryIntentActivities(view, PackageManager.MATCH_DEFAULT_ONLY).map { it.activityInfo }
    val (immich, players) = handlers.partition { isImmich(ctx, it) }
    if (players.isEmpty()) {
      return ExternalPlayerOpenResult.NO_PLAYER
    }

    @Suppress("DEPRECATION")
    val preferred = packageManager.resolveActivity(view, PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo
    val target = when {
      // The user has a default video player: Android opens it directly
      preferred != null && players.any { it.packageName == preferred.packageName && it.name == preferred.name } -> view
      // Only one other app can play the video: nothing to choose from
      players.size == 1 -> Intent(view).setClassName(players[0].packageName, players[0].name)
      // Immich is the default app for videos: offer the other apps instead of opening Immich again
      preferred != null && isImmich(ctx, preferred) ->
        Intent.createChooser(view, null).apply {
          putExtra(
            Intent.EXTRA_EXCLUDE_COMPONENTS,
            immich.map { ComponentName(it.packageName, it.name) }.toTypedArray(),
          )
        }
      // No default yet: the system dialog lets the user pick one "just once" or "always"
      else -> view
    }

    val launcher = activity ?: ctx
    if (launcher !is Activity) {
      target.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }

    return try {
      launcher.startActivity(target)
      ExternalPlayerOpenResult.OPENED
    } catch (e: ActivityNotFoundException) {
      Log.w(TAG, "No activity found to play $uri", e)
      ExternalPlayerOpenResult.NO_PLAYER
    } catch (e: SecurityException) {
      throw FlutterError("OPEN_FAILED", e.message, null)
    }
  }
}
