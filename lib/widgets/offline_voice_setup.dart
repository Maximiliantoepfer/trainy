import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/cardio_l10n.dart';
import '../providers/cardio_provider.dart';

/// The start dialog has already checked the voice. The profile checks on demand.
class OfflineVoiceSetup extends StatefulWidget {
  const OfflineVoiceSetup({required this.provider, this.onReady, super.key});

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  final CardioProvider provider;
  final VoidCallback? onReady;

  @override
  State<OfflineVoiceSetup> createState() => _OfflineVoiceSetupState();
}

class _OfflineVoiceSetupState extends State<OfflineVoiceSetup>
    with WidgetsBindingObserver {
  late bool? _ready = widget.onReady == null ? null : false;
  bool _checking = false;
  bool _returning = false;
  bool _manual = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Returning from Android also happens after cancellation or a partial download.
    if (_returning && state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    if (_checking) return;
    _returning = false;
    setState(() => _checking = true);
    final locale = Localizations.localeOf(context).toLanguageTag();
    final ready = await widget.provider.offlineVoiceReady(locale);
    if (!mounted) return;
    setState(() {
      _ready = ready;
      _checking = false;
    });
    if (ready) widget.onReady?.call();
  }

  Future<void> _install() async {
    if (_returning) return;
    _returning = true;
    final opened = await widget.provider.openVoiceInstaller();
    if (!mounted || opened) return;
    _returning = false;
    setState(() => _manual = true);
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) return Text(context.session('checkingVoice'));
    if (_ready != false) {
      return TextButton.icon(
        icon: Icon(
          _ready == true
              ? Icons.check_circle_outline
              : Icons.record_voice_over_outlined,
        ),
        label: Text(
          context.session(_ready == true ? 'voiceReady' : 'checkVoice'),
        ),
        onPressed: _check,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          [
            context.session(_manual ? 'voiceManual' : 'voiceSetup'),
            if (widget.onReady != null) context.session('silentStart'),
          ].join(' '),
        ),
        Wrap(
          children: [
            if (!_manual)
              TextButton.icon(
                icon: const Icon(Icons.download_outlined),
                label: Text(context.session('installVoice')),
                onPressed: _install,
              ),
            TextButton(
              onPressed: _check,
              child: Text(context.session('recheckVoice')),
            ),
          ],
        ),
      ],
    );
  }
}
