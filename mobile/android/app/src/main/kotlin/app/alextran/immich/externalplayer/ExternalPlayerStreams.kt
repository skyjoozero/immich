package app.alextran.immich.externalplayer

import android.content.Context
import android.net.Uri
import android.os.HandlerThread
import android.os.ProxyFileDescriptorCallback
import android.system.ErrnoException
import android.system.OsConstants
import android.util.Log
import android.webkit.MimeTypeMap
import app.alextran.immich.core.HttpClientManager
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.io.Closeable
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.util.UUID
import java.util.concurrent.TimeUnit

private const val TAG = "ExternalPlayerStreams"
private const val AUTHORITY_SUFFIX = ".external_player.stream"
private const val FALLBACK_MIME_TYPE = "video/*"

/** Streams that stay registered. The player may open the same uri several times. */
private const val MAX_STREAMS = 8

/** Open requests kept per file descriptor, players read the index and the media data in turns. */
private const val MAX_CONNECTIONS = 3

/** Reading ahead this far on an open request is cheaper than starting a new one. */
private const val MAX_SKIP_BYTES = 512L * 1024

private const val MAX_READ_ATTEMPTS = 3
private const val READ_TIMEOUT_SECONDS = 30L

/** A video on the server that is streamed to another app. */
data class ExternalPlayerStream(val url: String, val displayName: String, val mimeType: String, val size: Long)

/**
 * Registry of the server videos that [ExternalPlayerStreamProvider] serves.
 *
 * The other app only ever gets a `content://` uri with a random token. The requests to the
 * server are made by Immich itself, with its own session, headers and client certificate.
 */
object ExternalPlayerStreams {
  private val streams = LinkedHashMap<String, ExternalPlayerStream>()

  fun authority(ctx: Context): String = ctx.packageName + AUTHORITY_SUFFIX

  fun client(): OkHttpClient =
    HttpClientManager.getClient().newBuilder()
      .cache(null)
      .readTimeout(READ_TIMEOUT_SECONDS, TimeUnit.SECONDS)
      .build()

  /**
   * Asks the server for the size and the type of the video.
   *
   * Returns null when the server does not answer range requests, the video cannot be seeked then.
   */
  @Throws(IOException::class)
  fun probe(url: String, displayName: String): ExternalPlayerStream? {
    val request = Request.Builder().url(url).header("Range", "bytes=0-0").build()
    client().newCall(request).execute().use { response ->
      if (!response.isSuccessful) {
        throw IOException("Unexpected response ${response.code} for the video")
      }

      // "bytes 0-0/1234"
      val size = response.header("Content-Range")?.substringAfterLast('/')?.toLongOrNull()
      if (response.code != 206 || size == null || size <= 0) {
        return null
      }

      val mimeType = response.header("Content-Type")?.substringBefore(';')?.trim()?.takeIf { it.startsWith("video/") }
        ?: MimeTypeMap.getSingleton()
          .getMimeTypeFromExtension(displayName.substringAfterLast('.', "").lowercase())
          ?.takeIf { it.startsWith("video/") }
        ?: FALLBACK_MIME_TYPE
      return ExternalPlayerStream(url, displayName, mimeType, size)
    }
  }

  fun register(ctx: Context, stream: ExternalPlayerStream): Uri {
    val token = UUID.randomUUID().toString()
    synchronized(streams) {
      streams[token] = stream
      while (streams.size > MAX_STREAMS) {
        streams.remove(streams.keys.first())
      }
    }

    return Uri.Builder()
      .scheme("content")
      .authority(authority(ctx))
      .appendPath(token)
      .appendPath(stream.displayName)
      .build()
  }

  fun find(uri: Uri): ExternalPlayerStream? {
    val token = uri.pathSegments.firstOrNull() ?: return null
    return synchronized(streams) { streams[token] }
  }
}

/**
 * Serves the reads on a proxy file descriptor with range requests to the server.
 *
 * All callbacks run on [thread], one per open file descriptor.
 */
class ExternalPlayerStreamReader(
  private val stream: ExternalPlayerStream,
  private val thread: HandlerThread,
) : ProxyFileDescriptorCallback() {
  private val client = ExternalPlayerStreams.client()

  // Least recently used first
  private val connections = ArrayList<Connection>()

  override fun onGetSize(): Long = stream.size

  override fun onRead(offset: Long, size: Int, data: ByteArray): Int {
    if (offset < 0) {
      throw ErrnoException("onRead", OsConstants.EINVAL)
    }
    if (offset >= stream.size) {
      return 0
    }

    val count = minOf(size.toLong(), stream.size - offset).toInt()
    var attempt = 1
    while (true) {
      var connection: Connection? = null
      try {
        connection = acquire(offset)
        connection.skipTo(offset)
        connection.readFully(data, count)
        return count
      } catch (e: IOException) {
        connection?.let { discard(it) }
        if (attempt++ >= MAX_READ_ATTEMPTS) {
          Log.w(TAG, "Failed to read $count bytes at $offset", e)
          throw ErrnoException("onRead", OsConstants.EIO)
        }
      }
    }
  }

  override fun onRelease() {
    connections.forEach { it.close() }
    connections.clear()
    thread.quitSafely()
  }

  private fun acquire(offset: Long): Connection {
    val reusable = connections
      .filter { it.position <= offset && offset - it.position <= MAX_SKIP_BYTES }
      .maxByOrNull { it.position }
    if (reusable != null) {
      connections.remove(reusable)
      connections.add(reusable)
      return reusable
    }

    while (connections.size >= MAX_CONNECTIONS) {
      connections.removeAt(0).close()
    }
    return open(offset).also { connections.add(it) }
  }

  private fun discard(connection: Connection) {
    connections.remove(connection)
    connection.close()
  }

  private fun open(offset: Long): Connection {
    val request = Request.Builder().url(stream.url).header("Range", "bytes=$offset-").build()
    val response = client.newCall(request).execute()
    // A full response is only usable when it starts where the read starts
    if (response.code != 206 && !(response.code == 200 && offset == 0L)) {
      response.close()
      throw IOException("Unexpected response ${response.code} for the range starting at $offset")
    }
    return Connection(response, offset)
  }

  private class Connection(private val response: Response, var position: Long) : Closeable {
    private val input: InputStream = response.body?.byteStream() ?: throw IOException("Empty response")
    private val scratch = ByteArray(16 * 1024)

    fun skipTo(offset: Long) {
      while (position < offset) {
        val read = input.read(scratch, 0, minOf(scratch.size.toLong(), offset - position).toInt())
        if (read < 0) {
          throw EOFException("The response ended at $position, before $offset")
        }
        position += read
      }
    }

    fun readFully(data: ByteArray, count: Int) {
      var done = 0
      while (done < count) {
        val read = input.read(data, done, count - done)
        if (read < 0) {
          // The position no longer matters, the connection is discarded
          throw EOFException("The response ended after ${position + done}")
        }
        done += read
      }
      position += done
    }

    override fun close() {
      try {
        response.close()
      } catch (e: Exception) {
        Log.w(TAG, "Failed to close a response", e)
      }
    }
  }
}
