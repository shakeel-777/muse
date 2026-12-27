import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import 'tactile_widgets.dart';

/// Host sheet for PIN-protected zero-install Wi-Fi Jam Sessions.
Future<void> showWifiJamSheet(
  BuildContext context,
  MuseController controller,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _WifiJamSheet(controller: controller),
  );
}

class _WifiJamSheet extends StatefulWidget {
  final MuseController controller;

  const _WifiJamSheet({required this.controller});

  @override
  State<_WifiJamSheet> createState() => _WifiJamSheetState();
}

class _WifiJamSheetState extends State<_WifiJamSheet> {
  bool _busy = false;

  Future<void> _startJam() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.controller.startWifiJam();
    } catch (e) {
      if (mounted) {
        showMuseSnackBar(context, 'Could not start Jam: $e', isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stopJam() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.controller.stopWifiJam();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return AnimatedBuilder(
      animation: controller,
      builder: (ctx, _) {
        final p = ctx.muse;
        final jam = controller.wifiJam;
        final running = jam.isRunning;

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Center(child: SheetHandle()),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: (running ? p.tealOffline : p.amberAccent)
                              .withValues(alpha: p.isDark ? 0.20 : 0.14),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.group_rounded,
                          color: running ? p.tealOffline : p.amberAccent,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Wi-Fi Jam Session',
                              style: Theme.of(ctx).textTheme.titleLarge,
                            ),
                            Text(
                              running
                                  ? '${jam.activeGuestCount} online · ${jam.guestRequestCount} queued'
                                  : 'Friends join from any browser on your Wi-Fi',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(ctx).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Start a local party queue on your Wi-Fi or mobile hotspot (port 47893). Guests open the address below on any phone browser (no app install required), enter the 6-digit PIN, upvote tracks, and queue songs onto your speaker.',
                    style: Theme.of(ctx).textTheme.bodySmall
                        ?.copyWith(fontSize: 13, height: 1.45),
                  ),
                  const SizedBox(height: 16),
                  if (running) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: p.surfaceElevated,
                        borderRadius: BorderRadius.circular(MuseRadius.card),
                        border: Border.all(
                          color: p.tealOffline.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'OPEN IN ANY BROWSER',
                            style: Theme.of(ctx).textTheme.labelSmall?.copyWith(
                              color: p.tealOffline,
                              letterSpacing: 0.7,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Expanded(
                                child: SelectableText(
                                  jam.primaryUrl,
                                  style: Theme.of(ctx).textTheme.titleMedium
                                      ?.copyWith(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 16,
                                      ),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Copy invite link and PIN',
                                icon: Icon(
                                  Icons.copy_rounded,
                                  size: 19,
                                  color: p.amberAccent,
                                ),
                                onPressed: () {
                                  final invite =
                                      'Join my Muse Wi-Fi Jam: ${jam.primaryUrl} (PIN: ${jam.pin})';
                                  Clipboard.setData(
                                    ClipboardData(text: invite),
                                  );
                                  showMuseSnackBar(
                                    ctx,
                                    'Copied Jam link and PIN to clipboard',
                                  );
                                },
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Text(
                                '6-digit PIN:',
                                style: Theme.of(ctx).textTheme.bodySmall,
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: p.amberAccent.withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: SelectableText(
                                  jam.pin,
                                  style: TextStyle(
                                    color: p.amberAccent,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 16,
                                    letterSpacing: 2.0,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Private LAN only, constant-time PIN check, brute-force lockout, queue rate limits, and 30-min idle auto-stop.',
                            style: Theme.of(ctx).textTheme.labelSmall,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: p.danger,
                          side: BorderSide(
                            color: p.danger.withValues(alpha: 0.5),
                          ),
                        ),
                        onPressed: _busy ? null : _stopJam,
                        icon: const Icon(Icons.stop_circle_outlined, size: 18),
                        label: Text(_busy ? 'Stopping...' : 'Stop Wi-Fi Jam'),
                      ),
                    ),
                  ] else
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _busy ? null : _startJam,
                        icon: _busy
                            ? SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: p.amberAccent,
                                ),
                              )
                            : const Icon(Icons.play_arrow_rounded, size: 20),
                        label: Text(_busy ? 'Starting...' : 'Start Wi-Fi Jam'),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
