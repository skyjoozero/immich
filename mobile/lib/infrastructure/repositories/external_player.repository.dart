import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/platform/external_player_api.g.dart';
import 'package:immich_mobile/services/api.service.dart';
import 'package:immich_mobile/utils/image_url_builder.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

enum ExternalPlayerResult {
  /// The video was handed over to another app
  opened,

  /// No other app on the device can play the video
  noPlayer,

  /// The video is not available from the requested source
  notFound,

  /// The server cannot stream the video
  unsupported,

  /// The download was cancelled by the user
  cancelled,

  failed,
}

/// Plays videos in the video player app of the device instead of the in-app player. Android only.
class ExternalPlayerRepository {
  static final Logger _log = Logger('ExternalPlayerRepository');
  static final RegExp _pathSeparators = RegExp(r'[\\/]');

  /// Folder inside the temporary directory, shared through the file provider declared in
  /// `android/app/src/main/res/xml/external_player_paths.xml`
  static const String _cacheDirectory = 'external_player';

  /// Written next to a download once it has finished, so a partial file is never reused
  static const String _completeMarker = '.complete';

  final ExternalPlayerHostApi _api;

  const ExternalPlayerRepository(this._api);

  /// Whether the video file of the device gallery can be played as is, without a download
  bool isOnDevice(BaseAsset asset) => asset.localId != null && !asset.isEdited;

  /// Hands the gallery video of [asset] over to the player. Opens at once since nothing is copied.
  Future<ExternalPlayerResult> openOnDevice(BaseAsset asset) async {
    final localId = asset.localId;
    if (localId == null) {
      return ExternalPlayerResult.notFound;
    }

    try {
      return _toResult(await _api.openLocalVideo(localId));
    } catch (error, stack) {
      _log.severe('Failed to open local video $localId in an external player', error, stack);
      return ExternalPlayerResult.failed;
    }
  }

  /// Lets the player read the server video of [asset] while it plays, nothing is downloaded up front.
  ///
  /// The player gets a `content://` uri of the app instead of the server url: the app reads the
  /// video from the server on its behalf, so the session of the user never leaves the app.
  /// Plays the [original] file, or else the playback copy that the server transcoded.
  Future<ExternalPlayerResult> openStream(BaseAsset asset, {required bool original}) async {
    final remoteId = asset.remoteId;
    if (remoteId == null) {
      return ExternalPlayerResult.notFound;
    }

    try {
      final url = original
          ? getOriginalUrlForRemoteId(remoteId, edited: asset.isEdited)
          : getPlaybackUrlForRemoteId(remoteId);
      return _toResult(await _api.openVideoStream(url, _filename(asset, remoteId)));
    } catch (error, stack) {
      _log.severe('Failed to stream remote video $remoteId to an external player', error, stack);
      return ExternalPlayerResult.failed;
    }
  }

  /// Downloads the original video of [asset] into the app cache and hands it over to the player.
  ///
  /// For when streaming is not possible. As with [openStream], the server url is not passed on.
  Future<ExternalPlayerResult> openRemote(
    BaseAsset asset, {
    Completer<void>? cancelCompleter,
    void Function(double progress)? onDownloadProgress,
  }) async {
    final remoteId = asset.remoteId;
    if (remoteId == null) {
      return ExternalPlayerResult.notFound;
    }

    try {
      final file = await _download(
        asset,
        remoteId,
        cancelCompleter: cancelCompleter,
        onDownloadProgress: onDownloadProgress,
      );
      if (_isCancelled(cancelCompleter)) {
        return ExternalPlayerResult.cancelled;
      }
      if (file == null) {
        return ExternalPlayerResult.failed;
      }

      return _toResult(await _api.openVideoFile(file.path));
    } catch (error, stack) {
      _log.severe('Failed to open remote video $remoteId in an external player', error, stack);
      return ExternalPlayerResult.failed;
    }
  }

  /// Removes what is left over from earlier downloads: unfinished ones, and finished ones older than [maxAge].
  ///
  /// A video cannot be removed right after the hand over, the player reads the file for as long
  /// as it is open. Besides this clean up, the cache only ever holds the video opened last.
  Future<void> cleanupStaleFiles({Duration maxAge = const Duration(days: 1)}) async {
    try {
      // Nothing waits for a download that outlived the previous run of the app
      final tasks = await FileDownloader().allTasks(group: kExternalPlayerDownloadGroup);
      await FileDownloader().cancelTasksWithIds(tasks.map((task) => task.taskId).toList());

      final root = await _cacheRoot();
      if (!root.existsSync()) {
        return;
      }

      final expiry = DateTime.now().subtract(maxAge);
      for (final entity in root.listSync()) {
        final marker = File(p.join(entity.path, _completeMarker));
        if (!marker.existsSync() || marker.lastModifiedSync().isBefore(expiry)) {
          await _delete(entity);
        }
      }
    } catch (error, stack) {
      _log.warning('Failed to clean up the external player cache', error, stack);
    }
  }

  static ExternalPlayerResult _toResult(ExternalPlayerOpenResult result) => switch (result) {
    ExternalPlayerOpenResult.opened => ExternalPlayerResult.opened,
    ExternalPlayerOpenResult.noPlayer => ExternalPlayerResult.noPlayer,
    ExternalPlayerOpenResult.notFound => ExternalPlayerResult.notFound,
    ExternalPlayerOpenResult.unsupported => ExternalPlayerResult.unsupported,
  };

  static bool _isCancelled(Completer<void>? cancelCompleter) => cancelCompleter?.isCompleted ?? false;

  static String _filename(BaseAsset asset, String remoteId) {
    final name = asset.name.replaceAll(_pathSeparators, '_');
    final isUsable = name.replaceAll('_', '').isNotEmpty && name != '.' && name != '..';
    return isUsable ? name : remoteId;
  }

  static DownloadTask _task(String url, {required String directory, required String filename, String? taskId}) =>
      DownloadTask(
        taskId: taskId,
        url: url,
        headers: ApiService.getRequestHeaders(),
        filename: filename,
        directory: directory,
        baseDirectory: BaseDirectory.temporary,
        group: kExternalPlayerDownloadGroup,
        updates: Updates.statusAndProgress,
      );

  // Resolved through a task so that it always matches the location of the downloads
  static Future<Directory> _cacheRoot() async {
    final probe = _task('http://localhost', directory: _cacheDirectory, filename: 'probe');
    return File(await probe.filePath()).parent;
  }

  static Future<void> _delete(FileSystemEntity entity) async {
    if (entity.existsSync()) {
      await entity.delete(recursive: true);
    }
  }

  Future<File?> _download(
    BaseAsset asset,
    String remoteId, {
    Completer<void>? cancelCompleter,
    void Function(double progress)? onDownloadProgress,
  }) async {
    final taskId = 'external-player-$remoteId-${DateTime.now().microsecondsSinceEpoch}';
    final task = _task(
      getOriginalUrlForRemoteId(remoteId, edited: asset.isEdited),
      directory: '$_cacheDirectory/$remoteId',
      filename: _filename(asset, remoteId),
      taskId: taskId,
    );
    final file = File(await task.filePath());
    final directory = file.parent;
    final marker = File(p.join(directory.path, _completeMarker));

    // Opening the same video again does not download it again. An edited video is always
    // fetched anew, its content changes with the edits while its id stays the same.
    if (!asset.isEdited && file.existsSync() && marker.existsSync()) {
      onDownloadProgress?.call(1);
      return file;
    }

    // Videos can be large: keep at most the one that is about to be played
    await _delete(directory.parent);

    final downloader = FileDownloader();
    // Cancelling after the download has ended does nothing
    unawaited(cancelCompleter?.future.then((_) => downloader.cancelTaskWithId(taskId)));
    final statusUpdate = await downloader.download(
      task,
      onProgress: (value) {
        // Negative values report a failed, cancelled or paused task
        if (value >= 0 && !_isCancelled(cancelCompleter)) {
          onDownloadProgress?.call(value);
        }
      },
    );

    if (_isCancelled(cancelCompleter)) {
      await _delete(directory);
      return null;
    }

    if (statusUpdate.status != TaskStatus.complete) {
      await _delete(directory);
      _log.severe('Download of ${asset.name} failed with status ${statusUpdate.status}', statusUpdate.exception);
      return null;
    }

    await marker.create();
    return file;
  }
}
