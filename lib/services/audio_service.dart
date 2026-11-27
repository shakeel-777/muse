import 'dart:io';
import 'dart:convert';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'package:muse/main.dart' show resolveYtDlpExecutable, sanitizeSongTitle;

class AudioService {
  Future<String> downloadAudio(Video video, Function(double) onProgress) async {
    try {
      final home = Platform.environment['HOME'] ?? '/home/shakeel';
      final dir = Directory('$home/Music');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }

      var cleanTitle = sanitizeSongTitle(video.title, video.id.value);
      var filePath = '${dir.path}/$cleanTitle.m4a';
      var file = File(filePath);

      // If file exists AND is real (not a ghost 0-byte file), skip download
      if (await file.exists() && await file.length() > 0) {
        onProgress(1.0);
        return filePath;
      }

      // DELETE any ghost 0-byte file so yt-dlp doesn't skip it
      if (await file.exists()) {
        await file.delete();
      }

      final ytdlp = await resolveYtDlpExecutable();
      if (ytdlp == null) {
        return 'ERROR: yt-dlp executable not found';
      }

      onProgress(0.01);

      var process = await Process.start(
        ytdlp,
        [
          '--newline',
          '--no-warnings',
          '-f', 'bestaudio[ext=m4a]/bestaudio',
          '-o', filePath,
          '--',
          'https://www.youtube.com/watch?v=${video.id.value}'
        ]
      );

      process.stderr.transform(utf8.decoder).listen((_) {});

      process.stdout.transform(utf8.decoder).listen((data) {
        if (data.contains('[download]') && data.contains('%')) {
          final regex = RegExp(r'\[download\]\s+(\d+\.\d+)%');
          final match = regex.firstMatch(data);
          if (match != null) {
            final percent = double.tryParse(match.group(1) ?? '0') ?? 0;
            onProgress(percent / 100.0);
          }
        }
      });

      final exitCode = await process.exitCode;

      if (exitCode == 0 && await file.exists() && await file.length() > 0) {
        onProgress(1.0);
        return filePath;
      } else {
        if (await file.exists()) await file.delete();
        return 'ERROR: Download failed. Check internet connection.';
      }
    } catch (e) {
      return 'ERROR: $e';
    }
  }
}
