import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'dart:io';

void main() async {
  final yt = YoutubeExplode();
  final clients = [
    YoutubeApiClient.androidVr,
    YoutubeApiClient.safari,
    YoutubeApiClient.tv,
    YoutubeApiClient.mweb,
    YoutubeApiClient.androidMusic
  ];

  for (final client in clients) {
    try {
      final manifest = await yt.videos.streamsClient.getManifest('7wtfhZwyrcc', ytClients: [client]);
      final streamInfo = manifest.audioOnly.withHighestBitrate();
      print('SUCCESS with ${client.payload['context']['client']['clientName']}');
    } catch (e) {
      print('FAILED with ${client.payload['context']['client']['clientName']}: $e');
    }
  }
  yt.close();
}
