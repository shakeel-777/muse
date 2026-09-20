import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'dart:io';

void main() async {
  final yt = YoutubeExplode();
  try {
    final manifest = await yt.videos.streamsClient.getManifest('7wtfhZwyrcc');
    final streamInfo = manifest.audioOnly.withHighestBitrate();
    final stream = yt.videos.streamsClient.get(streamInfo);
    
    final file = File('test_audio.m4a');
    final sink = file.openWrite();
    int downloaded = 0;
    
    await for (final chunk in stream) {
      sink.add(chunk);
      downloaded += chunk.length;
      print('Downloaded: $downloaded bytes');
      if (downloaded > 100000) break; // test 100kb
    }
    
    await sink.flush();
    await sink.close();
    print('SUCCESS! Downloaded to test_audio.m4a');
  } catch (e) {
    print('FAILED: $e');
  } finally {
    yt.close();
  }
}
