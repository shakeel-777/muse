part of 'sheets.dart';

/// Launches or switches Muse DJ with clear empty-collection feedback.
Future<void> triggerMuseDjWithFeedback(
  BuildContext context,
  MuseController controller, {
  DjVibe? vibe,
  bool startFresh = false,
}) async {
  final result = startFresh
      ? await controller.startMuseDj(vibe: vibe ?? DjVibe.autoMix)
      : await controller.switchDjVibe(vibe: vibe);
  if (!context.mounted) return;
  if (result == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Add a song or connect online to launch a Muse DJ session.',
        ),
      ),
    );
  }
}

/// Interactive Muse DJ 2.0 Studio sheet: live DJ Face, persona picker,
/// Ask-the-DJ prompt, steering buttons, discovery dial, BYOK AI settings, and set queue.
Future<void> showMuseDjSheet(
  BuildContext context,
  MuseController controller,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetCtx) => _MuseDjStudioSheet(controller: controller),
  );
}

class _MuseDjStudioSheet extends StatefulWidget {
  final MuseController controller;

  const _MuseDjStudioSheet({required this.controller});

  @override
  State<_MuseDjStudioSheet> createState() => _MuseDjStudioSheetState();
}

class _MuseDjStudioSheetState extends State<_MuseDjStudioSheet> {
  final TextEditingController _promptCtrl = TextEditingController();

  @override
  void dispose() {
    _promptCtrl.dispose();
    super.dispose();
  }

  String _discoveryLabel(double level) {
    if (level <= 0.10) return 'Pure Library';
    if (level <= 0.35) return 'Mostly Familiar';
    if (level <= 0.65) return 'Balanced Mix';
    if (level <= 0.85) return 'Adventurous';
    return 'Deep Discovery';
  }

  Future<void> _submitPrompt(BuildContext ctx, String raw) async {
    final text = raw.trim();
    if (text.isEmpty) return;
    FocusScope.of(ctx).unfocus();
    _promptCtrl.clear();
    final res = await widget.controller.askMuseDj(text);
    if (!ctx.mounted) return;
    if (res == null) {
      ScaffoldMessenger.of(ctx).showSnackBar(
        const SnackBar(
          content: Text(
            'Add a song or connect online to launch a custom DJ mix.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;

    return DraggableScrollableSheet(
      initialChildSize: 0.84,
      minChildSize: 0.45,
      maxChildSize: 0.95,
      expand: false,
      builder: (_, scrollCtrl) => AnimatedBuilder(
        animation: controller,
        builder: (ctx, _) {
          final p = ctx.muse;
          final djSet = controller.currentDjSet;
          final isActive = controller.isDjActive && djSet != null;
          final loading = controller.djLoading;
          final persona = controller.djPersona;
          final feedback = controller.currentDjFeedback;
          final feedbackMsg = controller.djFeedbackBanner;
          final liveQueue = controller.localQueue;
          final liveIdx = controller.localQueueIndex;
          final usingLiveQueue =
              liveQueue.isNotEmpty &&
              liveIdx >= 0 &&
              liveIdx < liveQueue.length;
          final liveDjQueue = isActive
              ? (usingLiveQueue ? liveQueue.sublist(liveIdx) : djSet.tracks)
              : const <String>[];

          return Column(
            children: [
              const SizedBox(height: 12),
              const SheetHandle(),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 10, 10),
                child: Row(
                  children: [
                    DjAvatarRing(persona: persona, size: 50, isLive: isActive),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${persona.displayName} · Muse DJ',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(ctx).textTheme.titleLarge,
                          ),
                          Text(
                            isActive
                                ? 'Live set #${controller.djSetNumber} · ${djSet.vibe.label}'
                                : persona.role,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(ctx).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Optional AI Host settings (Ollama / BYOK)',
                      icon: Icon(
                        Icons.tune_rounded,
                        color: controller.djAiConfig.isConfigured
                            ? p.tealOffline
                            : p.inkMuted,
                        size: 20,
                      ),
                      onPressed: () => showDjAiSettingsSheet(ctx, controller),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: p.border),
              Expanded(
                child: ListView(
                  controller: scrollCtrl,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.fromLTRB(
                    18,
                    14,
                    18,
                    MediaQuery.viewInsetsOf(ctx).bottom + 28,
                  ),
                  children: [
                    // 3 Selectable DJ Host Personas (with faces)
                    Row(
                      children: [
                        for (int i = 0; i < DjPersona.values.length; i++) ...[
                          if (i > 0) const SizedBox(width: 8),
                          Expanded(
                            child: _DjPersonaCard(
                              persona: DjPersona.values[i],
                              selected: persona == DjPersona.values[i],
                              isLive: false,
                              onTap: () =>
                                  controller.setDjPersona(DjPersona.values[i]),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 14),

                    // DJ Host Live Liner Note & Steering Card
                    Container(
                      padding: const EdgeInsets.all(15),
                      decoration: BoxDecoration(
                        color: Color.lerp(
                          p.surfaceElevated,
                          p.amberAccent,
                          p.isDark ? 0.12 : 0.08,
                        ),
                        borderRadius: BorderRadius.circular(MuseRadius.card),
                        border: Border.all(
                          color: isActive
                              ? p.amberAccent.withValues(alpha: 0.42)
                              : p.border,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: isActive
                                      ? p.amberAccent.withValues(
                                          alpha: p.isDark ? 0.22 : 0.13,
                                        )
                                      : p.surface,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  isActive ? 'ON AIR' : 'READY',
                                  style: TextStyle(
                                    color: isActive
                                        ? p.amberAccent
                                        : p.inkMuted,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.8,
                                  ),
                                ),
                              ),
                              if (isActive) ...[
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    djSet.subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(ctx).textTheme.labelSmall,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 9),
                          Text(
                            isActive ? djSet.title : persona.role,
                            style: Theme.of(ctx).textTheme.headlineSmall,
                          ),
                          const SizedBox(height: 5),
                          Text(
                            isActive ? djSet.commentary : persona.bio,
                            style: Theme.of(ctx).textTheme.bodyMedium
                                ?.copyWith(color: p.inkMuted, height: 1.45),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              FilledButton.icon(
                                onPressed: loading
                                    ? null
                                    : () => triggerMuseDjWithFeedback(
                                        ctx,
                                        controller,
                                        startFresh: !isActive,
                                      ),
                                icon: loading
                                    ? SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: p.amberAccent,
                                        ),
                                      )
                                    : Icon(
                                        isActive
                                            ? Icons.auto_awesome_rounded
                                            : Icons.play_arrow_rounded,
                                        size: 18,
                                      ),
                                label: Text(
                                  loading
                                      ? 'Mixing...'
                                      : (isActive
                                            ? 'Switch vibe'
                                            : 'Start ${persona.displayName}'),
                                ),
                              ),
                              if (controller.hasTrack) ...[
                                StudioPillButton(
                                  icon: feedback == true
                                      ? Icons.thumb_up_alt_rounded
                                      : Icons.thumb_up_alt_outlined,
                                  label: feedback == true
                                      ? 'Queued more'
                                      : 'More like this',
                                  active: feedback == true,
                                  activeColor: p.tealOffline,
                                  onTap: () {
                                    HapticFeedback.lightImpact();
                                    controller.giveDjFeedback(positive: true);
                                  },
                                ),
                                StudioPillButton(
                                  icon: feedback == false
                                      ? Icons.thumb_down_alt_rounded
                                      : Icons.thumb_down_alt_outlined,
                                  label: 'Less',
                                  active: feedback == false,
                                  activeColor: p.coralLiked,
                                  onTap: () {
                                    HapticFeedback.lightImpact();
                                    controller.giveDjFeedback(positive: false);
                                  },
                                ),
                              ],
                              if (isActive)
                                OutlinedButton(
                                  onPressed: controller.stopMuseDj,
                                  child: const Text('End DJ'),
                                ),
                            ],
                          ),
                          if (feedbackMsg != null &&
                              feedbackMsg.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: p.tealOffline.withValues(
                                  alpha: p.isDark ? 0.18 : 0.12,
                                ),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: p.tealOffline.withValues(alpha: 0.42),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.check_circle_rounded,
                                    size: 15,
                                    color: p.tealOffline,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      feedbackMsg,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: p.ink,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Ask the DJ Natural-Language Mood Prompt
                    Text(
                      'Ask ${persona.displayName}',
                      style: Theme.of(ctx).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _promptCtrl,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (v) => _submitPrompt(ctx, v),
                            decoration: const InputDecoration(
                              hintText:
                                  'e.g. rainy midnight drive, gym hype...',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: loading
                              ? null
                              : () => _submitPrompt(ctx, _promptCtrl.text),
                          child: const Text('Mix'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final quick in const [
                          'Chill down',
                          'Raise energy',
                          'Throwback',
                          'Surprise me',
                        ])
                          StudioPillButton(
                            label: quick,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            onTap: loading
                                ? null
                                : () => _submitPrompt(ctx, quick),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // Discovery Dial (Familiar <-> Adventurous)
                    Container(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
                      decoration: BoxDecoration(
                        color: p.surfaceElevated.withValues(alpha: 0.60),
                        borderRadius: BorderRadius.circular(MuseRadius.pane),
                        border: Border.all(color: p.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Discovery dial',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(ctx).textTheme.titleMedium,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  '${_discoveryLabel(controller.djDiscoveryLevel)} (${(controller.djDiscoveryLevel * 100).round()}%)',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.end,
                                  style: TextStyle(
                                    color: p.amberAccent,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          Slider(
                            value: controller.djDiscoveryLevel,
                            min: 0.0,
                            max: 1.0,
                            divisions: 10,
                            onChanged: controller.setDjDiscoveryLevel,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Choose a vibe',
                      style: Theme.of(ctx).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final vibe in DjVibe.values)
                          StudioPillButton(
                            label: vibe.label,
                            active: isActive && djSet.vibe == vibe,
                            activeColor: vibe == DjVibe.offlineRoadMix
                                ? p.tealOffline
                                : p.amberAccent,
                            onTap: loading
                                ? null
                                : () => triggerMuseDjWithFeedback(
                                    ctx,
                                    controller,
                                    vibe: vibe,
                                    startFresh: !isActive,
                                  ),
                          ),
                      ],
                    ),
                    if (isActive && liveDjQueue.isNotEmpty) ...[
                      const SizedBox(height: 22),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'In this set',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(ctx).textTheme.titleMedium,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: p.tealOffline.withValues(
                                  alpha: p.isDark ? 0.18 : 0.12,
                                ),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                'Endless · auto-refills',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.tealOffline,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      for (int i = 0; i < math.min(liveDjQueue.length, 20); i++)
                        TrackListRow(
                          controller: controller,
                          entry: liveDjQueue[i],
                          index: i + 1,
                          onTap: () {
                            if (usingLiveQueue) {
                              if (i == 0) {
                                controller.togglePlayPause();
                              } else {
                                controller.jumpToUpcomingAt(i - 1);
                              }
                            } else {
                              controller.playLocalTrack(
                                liveDjQueue[i],
                                queue: liveDjQueue,
                                index: i,
                                preserveDj: true,
                              );
                            }
                          },
                        ),
                    ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _DjPersonaCard extends StatelessWidget {
  final DjPersona persona;
  final bool selected;
  final bool isLive;
  final VoidCallback onTap;

  const _DjPersonaCard({
    required this.persona,
    required this.selected,
    required this.isLive,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return ScaleOnPress(
      onTap: onTap,
      semanticLabel: 'Select ${persona.displayName} DJ host',
      child: AnimatedContainer(
        duration: MuseMotion.fast,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? p.surfaceElevated : p.surface,
          borderRadius: BorderRadius.circular(MuseRadius.pane),
          border: Border.all(
            color: selected ? p.amberAccent : p.border,
            width: selected ? 1.4 : 1.0,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DjAvatarRing(persona: persona, size: 42, isLive: isLive),
            const SizedBox(height: 6),
            Text(
              persona.displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: selected ? p.ink : p.inkMuted,
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Optional BYOK AI Host settings modal (Local Ollama / Gemini / OpenAI, default Off).
Future<void> showDjAiSettingsSheet(
  BuildContext context,
  MuseController controller,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) =>
        _DjAiSettingsSheet(parentContext: context, controller: controller),
  );
}

class _DjAiSettingsSheet extends StatefulWidget {
  final BuildContext parentContext;
  final MuseController controller;

  const _DjAiSettingsSheet({
    required this.parentContext,
    required this.controller,
  });

  @override
  State<_DjAiSettingsSheet> createState() => _DjAiSettingsSheetState();
}

class _DjAiSettingsSheetState extends State<_DjAiSettingsSheet> {
  late DjAiProvider _provider;
  late final TextEditingController _endpointCtrl;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _keyCtrl;

  @override
  void initState() {
    super.initState();
    final cfg = widget.controller.djAiConfig;
    _provider = cfg.provider;
    _endpointCtrl = TextEditingController(text: cfg.endpoint);
    _modelCtrl = TextEditingController(text: cfg.model);
    _keyCtrl = TextEditingController(text: cfg.apiKey);
  }

  @override
  void dispose() {
    _endpointCtrl.dispose();
    _modelCtrl.dispose();
    _keyCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          12,
          20,
          MediaQuery.viewInsetsOf(context).bottom + 20,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Center(child: SheetHandle()),
              const SizedBox(height: 14),
              Text(
                'Optional AI Host Engine',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 4),
              Text(
                'Muse DJ works 100% locally by default. Optionally connect local Ollama or your own API key for dynamic host banter. Stored strictly on this device.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final prov in DjAiProvider.values)
                    ChoiceChip(
                      label: Text(prov.label),
                      selected: _provider == prov,
                      selectedColor: p.amberAccent,
                      labelStyle: TextStyle(
                        color: _provider == prov ? p.inkOnAccent : p.ink,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                      onSelected: (_) {
                        if (_provider == prov) return;
                        setState(() {
                          _provider = prov;
                          _endpointCtrl.text = prov.defaultEndpoint;
                          _modelCtrl.text = prov.defaultModel;
                        });
                      },
                    ),
                ],
              ),
              if (_provider != DjAiProvider.off) ...[
                const SizedBox(height: 14),
                TextField(
                  controller: _endpointCtrl,
                  decoration: InputDecoration(
                    labelText: 'Endpoint URL',
                    hintText: _provider.defaultEndpoint,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _modelCtrl,
                  decoration: InputDecoration(
                    labelText: 'Model name',
                    hintText: _provider.defaultModel,
                  ),
                ),
                if (_provider == DjAiProvider.gemini ||
                    _provider == DjAiProvider.openai) ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: _keyCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'API Key (stored locally only)',
                    ),
                  ),
                ],
              ],
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () async {
                    final cfg = DjAiConfig(
                      provider: _provider,
                      endpoint: _endpointCtrl.text.trim(),
                      model: _modelCtrl.text.trim(),
                      apiKey: _keyCtrl.text.trim(),
                    );
                    await widget.controller.setDjAiConfig(cfg);
                    if (context.mounted) Navigator.pop(context);
                    if (widget.parentContext.mounted) {
                      showMuseSnackBar(
                        widget.parentContext,
                        _provider == DjAiProvider.off
                            ? 'Muse DJ switched to Local Engine'
                            : 'Saved ${_provider.label} host settings',
                      );
                    }
                  },
                  child: const Text('Save host settings'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Private, 100% local listening insights modal ("Muse Pulse").
Future<void> showListeningPulseSheet(
  BuildContext context,
  MuseController controller,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetCtx) => DraggableScrollableSheet(
      initialChildSize: 0.78,
      minChildSize: 0.45,
      maxChildSize: 0.94,
      expand: false,
      builder: (_, scrollCtrl) => AnimatedBuilder(
        animation: controller,
        builder: (ctx, _) {
          final p = ctx.muse;
          final stats = controller.listeningStats;
          final uniqueCollectionCount = <String>{
            ...controller.librarySongs.map((f) => normalizeTrackKey(f.path)),
            ...controller.likedSongs.map(normalizeTrackKey),
          }..removeWhere((k) => k.isEmpty);
          final maxBucket = stats.hourBuckets.fold<int>(
            0,
            (m, v) => math.max(m, v),
          );

          return Column(
            children: [
              const SizedBox(height: 12),
              const SheetHandle(),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: p.tealOffline.withValues(
                          alpha: p.isDark ? 0.20 : 0.14,
                        ),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.insights_rounded,
                        color: p.tealOffline,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Muse Pulse',
                            style: Theme.of(ctx).textTheme.titleLarge,
                          ),
                          Text(
                            'Private on-device listening insights · Zero tracking',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(ctx).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Share Muse Pulse PNG card',
                      icon: Icon(
                        Icons.ios_share_rounded,
                        color: p.amberAccent,
                        size: 20,
                      ),
                      onPressed: () {
                        Navigator.pop(sheetCtx);
                        showSharePulseCardSheet(context, controller);
                      },
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: p.border),
              Expanded(
                child: ListView(
                  controller: scrollCtrl,
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
                  children: [
                    // 3 KPI tiles
                    Row(
                      children: [
                        Expanded(
                          child: _PulseStatTile(
                            label: 'Total plays',
                            value: '${stats.totalPlays}',
                            accent: p.amberAccent,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _PulseStatTile(
                            label: stats.totalListenSeconds > 0
                                ? 'Listen time'
                                : 'Unique tracks',
                            value: stats.totalListenSeconds > 0
                                ? stats.formattedListenTime
                                : '${stats.uniqueTracksPlayed}',
                            accent: p.tealOffline,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _PulseStatTile(
                            label: 'Collection',
                            value: '${uniqueCollectionCount.length}',
                            accent: p.coralLiked,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // 24-hour rhythm chart
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: p.surfaceElevated.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(MuseRadius.card),
                        border: Border.all(color: p.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Listening rhythm',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(ctx).textTheme.titleMedium,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  stats.peakPeriodLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.end,
                                  style: TextStyle(
                                    color: p.amberAccent,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          SizedBox(
                            height: 62,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                for (int h = 0; h < 24; h++)
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 1.5,
                                      ),
                                      child: FractionallySizedBox(
                                        heightFactor: maxBucket > 0
                                            ? (0.14 +
                                                      0.86 *
                                                          (stats.hourBuckets[h] /
                                                              maxBucket))
                                                  .clamp(0.14, 1.0)
                                            : 0.14,
                                        alignment: Alignment.bottomCenter,
                                        child: Container(
                                          decoration: BoxDecoration(
                                            color:
                                                maxBucket > 0 &&
                                                    h == stats.peakHour
                                                ? p.amberAccent
                                                : p.inkMuted.withValues(
                                                    alpha:
                                                        stats.hourBuckets[h] > 0
                                                        ? 0.55
                                                        : 0.20,
                                                  ),
                                            borderRadius: BorderRadius.circular(
                                              3,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                '12a',
                                style: Theme.of(ctx).textTheme.labelSmall,
                              ),
                              Text(
                                '6a',
                                style: Theme.of(ctx).textTheme.labelSmall,
                              ),
                              Text(
                                '12p',
                                style: Theme.of(ctx).textTheme.labelSmall,
                              ),
                              Text(
                                '6p',
                                style: Theme.of(ctx).textTheme.labelSmall,
                              ),
                              Text(
                                '11p',
                                style: Theme.of(ctx).textTheme.labelSmall,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),

                    if (stats.topArtists.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      Text(
                        'Top artists',
                        style: Theme.of(ctx).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      for (int i = 0; i < stats.topArtists.length; i++)
                        ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 6,
                          ),
                          leading: SizedBox(
                            width: 24,
                            child: Text(
                              '${i + 1}',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: i == 0 ? p.amberAccent : p.inkMuted,
                                fontWeight: FontWeight.w700,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                          title: Text(
                            stats.topArtists[i].artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          trailing: Text(
                            '${stats.topArtists[i].plays} plays',
                            style: Theme.of(ctx).textTheme.labelSmall,
                          ),
                          onTap: () {
                            final artist = stats.topArtists[i].artist;
                            if (controller.tracksForArtist(artist).isEmpty) {
                              return;
                            }
                            Navigator.pop(sheetCtx);
                            openArtistMixIfAvailable(
                              context,
                              controller,
                              artist,
                            );
                          },
                        ),
                    ],

                    if (stats.topTracks.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Most replayed',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(ctx).textTheme.titleMedium,
                            ),
                          ),
                          TextButton.icon(
                            onPressed: () {
                              final queue = stats.topTracks
                                  .map((e) => e.entry)
                                  .toList();
                              controller.playLocalTrack(
                                queue.first,
                                queue: queue,
                                index: 0,
                              );
                              Navigator.pop(sheetCtx);
                            },
                            icon: const Icon(
                              Icons.play_arrow_rounded,
                              size: 17,
                            ),
                            label: const Text('Play top mix'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      for (int i = 0; i < stats.topTracks.length; i++)
                        TrackListRow(
                          controller: controller,
                          entry: stats.topTracks[i].entry,
                          index: i + 1,
                          onTap: () {
                            final queue = stats.topTracks
                                .map((e) => e.entry)
                                .toList();
                            controller.playLocalTrack(
                              queue[i],
                              queue: queue,
                              index: i,
                            );
                          },
                        ),
                    ] else
                      Padding(
                        padding: const EdgeInsets.only(top: 18),
                        child: MuseStatusView(
                          icon: Icons.headphones_rounded,
                          title: 'Play a few tracks to build your Pulse',
                          message: 'Muse tracks play counts and listening hours strictly on your device.',
                          iconColor: p.tealOffline,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

class _PulseStatTile extends StatelessWidget {
  final String label;
  final String value;
  final Color accent;

  const _PulseStatTile({
    required this.label,
    required this.value,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: p.surfaceElevated.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(MuseRadius.pane),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
              color: accent,
              fontSize: 19,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelSmall,
          ),
        ],
      ),
    );
  }
}
