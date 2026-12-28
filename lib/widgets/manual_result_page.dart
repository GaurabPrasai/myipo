import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/cdsc_bulk_result_service.dart';
import '../theme/app_theme.dart';
import 'cdsc_result_webview.dart';

/// Full-screen manual fallback route showing saved BOID quick-copy chips above
/// CDSC's official `iporesult.cdsc.com.np` portal.
class ManualResultPage extends StatefulWidget {
  final List<BulkBoidTarget> targets;
  final Widget Function(BuildContext)? webViewBuilder;

  const ManualResultPage({
    super.key,
    this.targets = const [],
    this.webViewBuilder,
  });

  @override
  State<ManualResultPage> createState() => _ManualResultPageState();
}

class _ManualResultPageState extends State<ManualResultPage> {
  final GlobalKey<CdscResultWebViewState> _webViewKey =
      GlobalKey<CdscResultWebViewState>();

  Future<void> _copyBoid(BulkBoidTarget target) async {
    await Clipboard.setData(ClipboardData(text: target.boid));
    HapticFeedback.selectionClick();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            'Copied BOID for ${target.label} — paste it into the BOID box below.',
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppBar(
        title: const Text('Check manually'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: () => _webViewKey.currentState?.reload(),
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            icon: Icon(
              Icons.refresh_rounded,
              size: 20,
              color: context.appInk,
            ),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.targets.isNotEmpty) ...[
              SizedBox(
                height: 48,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  children: [
                    for (var i = 0; i < widget.targets.length; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      _SavedBoidChip(
                        target: widget.targets[i],
                        onTap: () => _copyBoid(widget.targets[i]),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: context.appBorder),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: CdscResultWebView(
                    key: _webViewKey,
                    webViewBuilder: widget.webViewBuilder,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SavedBoidChip extends StatelessWidget {
  final BulkBoidTarget target;
  final VoidCallback onTap;

  const _SavedBoidChip({
    required this.target,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.appSurface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: context.appBorder),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.copy_rounded,
                size: 14,
                color: context.appInkMuted,
              ),
              const SizedBox(width: 6),
              Text(
                target.label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: context.appInk,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                target.maskedBoid,
                style: TextStyle(
                  fontSize: 11.5,
                  fontFamily: 'monospace',
                  color: context.appInkMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
