package app.alextran.immich.externalplayer

import androidx.core.content.FileProvider

/**
 * Serves the videos downloaded for an external player.
 *
 * A dedicated subclass keeps this provider from clashing in the merged manifest with the
 * file providers that plugins declare.
 */
class ExternalPlayerFileProvider : FileProvider()
