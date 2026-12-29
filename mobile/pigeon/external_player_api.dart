import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/external_player_api.g.dart',
    kotlinOut: 'android/app/src/main/kotlin/app/alextran/immich/externalplayer/ExternalPlayer.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.alextran.immich.externalplayer'),
    dartOptions: DartOptions(),
    dartPackageName: 'immich_mobile',
  ),
)
enum ExternalPlayerOpenResult {
  /// The video was handed over to another app
  opened,

  /// No other app on the device can play the video
  noPlayer,

  /// The video could not be found on the device
  notFound,

  /// The server cannot stream the video, it does not answer range requests
  unsupported,
}

/// Android only: hands a video over to the video player app of the device
@HostApi()
abstract class ExternalPlayerHostApi {
  /// Opens the video of the device gallery (MediaStore) with the given id
  ExternalPlayerOpenResult openLocalVideo(String localAssetId);

  /// Opens a video file stored in the `external_player` folder of the app cache
  ExternalPlayerOpenResult openVideoFile(String path);

  /// Streams the video at the given server url to the other app, which only gets a `content://` uri.
  /// The requests to the server are made by the app itself, with its own session.
  @async
  ExternalPlayerOpenResult openVideoStream(String url, String displayName);
}
