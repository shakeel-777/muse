import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

import 'services/audio_handler.dart';
import 'state/muse_controller.dart';
import 'theme/muse_theme.dart';
import 'widgets/adaptive_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  AudioPlayer.preparationTimeout = const Duration(seconds: 15);
  AudioPlayer.seekingTimeout = const Duration(seconds: 6);

  if (Platform.isAndroid || Platform.isIOS) {
    // MuseController owns app-level audio focus via AudioSession so Deck A and
    // Deck B never steal focus from each other or silently pause behind Dart's back.
    final audioContext = AudioContext(
      android: const AudioContextAndroid(
        isSpeakerphoneOn: false,
        stayAwake: true,
        contentType: AndroidContentType.music,
        usageType: AndroidUsageType.media,
        audioFocus: AndroidAudioFocus.none,
      ),
    );
    await AudioPlayer.global.setAudioContext(audioContext);
  }

  final controller = MuseController.instance;
  await controller.init();

  if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
    MyAudioHandler? createdHandler;
    try {
      controller.audioHandler = await AudioService.init(
        builder: () => createdHandler ??= MyAudioHandler(controller),
        config: const AudioServiceConfig(
          androidNotificationChannelId:
              'io.github.shakeel777.muse.channel.audio',
          androidNotificationChannelName: 'Muse Audio Playback',
          androidNotificationOngoing: true,
        ),
      );
    } catch (_) {
      controller.audioHandler = createdHandler ?? MyAudioHandler(controller);
    }
  } else {
    controller.audioHandler = MyAudioHandler(controller);
  }

  runApp(MuseApp(controller: controller));
}

class MuseApp extends StatelessWidget {
  final MuseController? controller;
  final bool enableConnectivityBanner;

  const MuseApp({
    super.key,
    this.controller,
    this.enableConnectivityBanner = true,
  });

  @override
  Widget build(BuildContext context) {
    final c = controller ?? MuseController.instance;
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: c.themeModeNotifier,
      builder: (context, mode, _) {
        return MaterialApp(
          title: 'Muse',
          debugShowCheckedModeBanner: false,
          themeMode: mode,
          theme: MuseTheme.light(),
          darkTheme: MuseTheme.dark(),
          home: AdaptiveShell(
            controller: c,
            enableConnectivityBanner: enableConnectivityBanner,
          ),
        );
      },
    );
  }
}
