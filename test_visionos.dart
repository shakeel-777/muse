import 'package:youtube_explode_dart/youtube_explode_dart.dart';

void main() async {
  final yt = YoutubeExplode();
  final visionOsClient = YoutubeApiClient({
    'context': {
      'client': {
        'clientName': 'VISIONOS',
        'clientVersion': '1.02',
        'deviceMake': 'Apple',
        'deviceModel': 'RealityDevice17,1',
        'osName': 'visionOS',
        'osVersion': '26.5.23O471',
        'userAgent':
            'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 '
            '(KHTML, like Gecko) Version/26.0 Safari/605.1.15',
        'hl': 'en',
        'timeZone': 'UTC',
        'utcOffsetMinutes': 0,
      },
    },
  }, 'https://www.youtube.com/youtubei/v1/player?prettyPrint=false');

  try {
    final manifest = await yt.videos.streamsClient.getManifest('7wtfhZwyrcc', ytClients: [visionOsClient]);
    final streamInfo = manifest.audioOnly.withHighestBitrate();
    print('SUCCESS! URL: ${streamInfo.url}');
  } catch (e) {
    print('FAILED: $e');
  } finally {
    yt.close();
  }
}
