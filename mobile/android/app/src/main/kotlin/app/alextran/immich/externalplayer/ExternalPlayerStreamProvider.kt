package app.alextran.immich.externalplayer

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Handler
import android.os.HandlerThread
import android.os.ParcelFileDescriptor
import android.os.storage.StorageManager
import android.provider.OpenableColumns
import java.io.FileNotFoundException
import java.io.IOException

/**
 * Lets a video player read a video straight from the server, without Immich downloading it first.
 *
 * The file descriptor handed out is seekable: its reads are answered by
 * [ExternalPlayerStreamReader] with range requests. Not exported, a player gets read access to a
 * single uri through the grant of the view intent.
 */
class ExternalPlayerStreamProvider : ContentProvider() {
  override fun onCreate(): Boolean = true

  override fun getType(uri: Uri): String? = ExternalPlayerStreams.find(uri)?.mimeType

  override fun query(
    uri: Uri,
    projection: Array<out String>?,
    selection: String?,
    selectionArgs: Array<out String>?,
    sortOrder: String?,
  ): Cursor? {
    val stream = ExternalPlayerStreams.find(uri) ?: return null
    val columns = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
    val row = columns.map { column ->
      when (column) {
        OpenableColumns.DISPLAY_NAME -> stream.displayName
        OpenableColumns.SIZE -> stream.size
        else -> null
      }
    }
    return MatrixCursor(columns, 1).apply { addRow(row) }
  }

  override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
    if (mode != "r") {
      throw FileNotFoundException("The video is read only")
    }
    val stream = ExternalPlayerStreams.find(uri) ?: throw FileNotFoundException("Unknown video $uri")
    val storageManager = context?.getSystemService(StorageManager::class.java)
      ?: throw FileNotFoundException("No storage manager")

    val thread = HandlerThread("ExternalPlayerStream").apply { start() }
    return try {
      storageManager.openProxyFileDescriptor(
        ParcelFileDescriptor.MODE_READ_ONLY,
        ExternalPlayerStreamReader(stream, thread),
        Handler(thread.looper),
      )
    } catch (e: IOException) {
      thread.quitSafely()
      throw FileNotFoundException("Failed to open $uri: ${e.message}")
    }
  }

  override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException()

  override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int =
    throw UnsupportedOperationException()

  override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
    throw UnsupportedOperationException()
}
