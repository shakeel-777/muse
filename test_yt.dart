import 'package:youtube_explode_dart/youtube_explode_dart.dart';
void main() async {
  final yt = YoutubeExplode();
  try {
    final manifest = await yt.videos.streamsClient.getManifest('7wtfhZwyrcc');
    final streamInfo = manifest.audioOnly.withHighestBitrate();
    print('SUCCESS: ${streamInfo.url}');
  } catch (e) {
    print('FAILED: $e');
  } finally {
    yt.close();
  }
}
