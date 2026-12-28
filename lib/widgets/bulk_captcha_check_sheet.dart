import 'dart:async';

import 'package:flutter/material.dart';

import '../services/captcha_ocr_service.dart';
import '../services/cdsc_bulk_result_service.dart';
import '../services/iporesult_service.dart';
import '../theme/app_theme.dart';
import 'shared_widgets.dart';

/// Modal sheet that runs a bulk BOID guest check with ONNX CAPTCHA OCR.
///
/// The CDSC portal is driven in a headless WebView; each CAPTCHA is read with
/// [CaptchaOcrEngine] and submitted automatically for every selected BOID.
class BulkCaptchaCheckSheet extends StatefulWidget {
  final List<BulkBoidTarget> targets;
  final String? preferredIssueLabel;
  final CaptchaOcrEngine? ocrEngine;
  final CdscPortalClient? portalClient;
  final CdscBulkResultRunner? runner;

  const BulkCaptchaCheckSheet({
    super.key,
    required this.targets,
    this.preferredIssueLabel,
    this.ocrEngine,
    this.portalClient,
    this.runner,
  });

  @override
  State<BulkCaptchaCheckSheet> createState() => _BulkCaptchaCheckSheetState();
}

class _BulkCaptchaCheckSheetState extends State<BulkCaptchaCheckSheet> {
  late final CdscBulkResultRunner _runner;
  late final bool _ownsRunner;

  bool _loadingIssues = true;
  String? _error;
  List<GuestIssue> _issues = [];
  GuestIssue? _selectedIssue;
  late Set<int> _selectedTargets;
  bool _running = false;
  bool _cancelRequested = false;
  int _completed = 0;
  int _total = 0;
  BulkBoidTarget? _currentTarget;
  final List<BulkCaptchaCheckResult> _results = [];

  @override
  void initState() {
    super.initState();
    _ownsRunner = widget.runner == null;
    _runner =
        widget.runner ??
        CdscBulkResultRunner(
          client: widget.portalClient ?? HeadlessCdscPortalClient(),
          ocr: widget.ocrEngine ?? OnnxCaptchaOcrService(),
        );
    _selectedTargets = {
      for (var i = 0; i < widget.targets.length; i++) i,
    };
    _loadIssues();
  }

  @override
  void dispose() {
    _cancelRequested = true;
    if (_ownsRunner) {
      unawaited(_runner.dispose());
    }
    super.dispose();
  }

  String _normalize(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  /// Finds the one issue whose name or symbol exactly matches the expected IPO.
  ///
  /// Partial or ambiguous matches return `null` so the user picks: similar
  /// names ("Himal Hydro" / "Upper Himal Hydro") are different companies.
  GuestIssue? _matchPreferredIssue(List<GuestIssue> issues) {
    final raw = (widget.preferredIssueLabel ?? '').trim();
    final label = _normalize(raw);
    if (label.isEmpty) return null;
    // Labels can look like "Company Name (SYMBOL)".
    final symbol = _normalize(
      RegExp(r'\(([^()]+)\)$').firstMatch(raw)?.group(1) ?? '',
    );
    final matches = issues.where((issue) {
      final name = _normalize(issue.name);
      final scrip = _normalize(issue.scrip);
      return name == label ||
          '$name$scrip' == label ||
          (scrip.isNotEmpty && (scrip == label || scrip == symbol));
    }).toList();
    return matches.length == 1 ? matches.single : null;
  }

  Future<void> _loadIssues() async {
    if (!mounted) return;
    setState(() {
      _loadingIssues = true;
      _error = null;
    });
    try {
      final issues = await _runner.loadIssues();
      if (!mounted) return;
      if (issues.isEmpty) {
        setState(() {
          _loadingIssues = false;
          _issues = [];
          _selectedIssue = null;
          _error = 'No published IPO results are available on CDSC right now.';
        });
        return;
      }
      final preferredLabel = (widget.preferredIssueLabel ?? '').trim();
      final preferred = _matchPreferredIssue(issues);
      setState(() {
        _loadingIssues = false;
        _issues = issues;
        if (preferredLabel.isEmpty) {
          // Never silently check the first company when the expected IPO is
          // unknown; require an explicit selection.
          _selectedIssue = null;
          _error = 'Select the IPO result you want to check.';
        } else if (preferred == null) {
          _selectedIssue = null;
          _error =
              'Could not find an exact match for "$preferredLabel" in CDSC\'s '
              'published result list. Select the company yourself if it is '
              'listed under another name.';
        } else {
          _selectedIssue = preferred;
          _error = null;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingIssues = false;
        _error = e.toString();
      });
    }
  }

  List<int> get _selectedIndexes {
    final indexes = _selectedTargets.toList()..sort();
    return indexes;
  }

  Future<void> _runBulkCheck() async {
    final issue = _selectedIssue;
    final indexes = _selectedIndexes;
    if (issue == null || indexes.isEmpty || _running) return;
    final targets = [for (final i in indexes) widget.targets[i]];
    setState(() {
      _running = true;
      _cancelRequested = false;
      _results.clear();
      _completed = 0;
      _total = targets.length;
      _currentTarget = null;
      _error = null;
    });
    try {
      await _runner.checkBulk(
        companyShareId: issue.id,
        targets: targets,
        onTargetStarted: (_, target) {
          if (!mounted) return;
          setState(() => _currentTarget = target);
        },
        onResult: (completed, total, result) {
          if (!mounted) return;
          setState(() {
            _completed = completed;
            _total = total;
            _results.add(result);
            _currentTarget = null;
          });
        },
        isCancelled: () => _cancelRequested,
      );
      if (!mounted) return;
      setState(() {
        _running = false;
        _currentTarget = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _currentTarget = null;
        _error = e.toString();
      });
    }
  }

  void _stopCheck() {
    if (!_running) return;
    setState(() => _cancelRequested = true);
  }

  int get _allottedCount =>
      _results.where((r) => r.isAllotted).length;

  int get _notAllottedCount =>
      _results.where((r) => r.result?.isAllotted == false).length;

  int get _errorCount => _results.where((r) => r.hasError).length;

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).padding.bottom;
    return PopScope(
      canPop: !_running,
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.9,
        ),
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const BottomSheetHandle(),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                child: Row(
                  children: [
                    Icon(
                      Icons.auto_awesome_rounded,
                      size: 20,
                      color: context.appAccent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Auto CAPTCHA Check',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: context.appInk,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: _running
                          ? null
                          : () => Navigator.of(context).pop(),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: context.appInkMuted,
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Runs the CDSC portal in a hidden WebView, reads each '
                        'CAPTCHA with ONNX OCR, and checks the selected BOIDs.',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: context.appInkMuted,
                        ),
                      ),
                      const SizedBox(height: 14),
                      if (_loadingIssues)
                        _buildLoading(context)
                      else if (_error != null && _issues.isEmpty)
                        _buildError(context)
                      else
                        ..._buildContent(context),
                    ],
                  ),
                ),
              ),
              if (!_loadingIssues && _issues.isNotEmpty)
                Padding(
                  padding: EdgeInsets.fromLTRB(20, 4, 20, 12 + bottom),
                  child: Column(
                    children: [
                      if (_error != null) ...[
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          margin: const EdgeInsets.only(bottom: 10),
                          decoration: BoxDecoration(
                            color: context.appErrorLight,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _error!,
                            style: TextStyle(
                              fontSize: 12,
                              color: context.appError,
                            ),
                          ),
                        ),
                      ],
                      if (_running)
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: _stopCheck,
                                icon: const Icon(Icons.stop_rounded, size: 18),
                                label: const Text('Stop'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              flex: 2,
                              child: ElevatedButton(
                                onPressed: null,
                                style: ElevatedButton.styleFrom(
                                  minimumSize: const Size.fromHeight(48),
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    AppSpinner(
                                      size: 15,
                                      color: context.appInkMuted,
                                    ),
                                    const SizedBox(width: 8),
                                    Text('Checking $_completed / $_total'),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        )
                      else
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            onPressed:
                                _selectedIssue == null ||
                                    _selectedTargets.isEmpty
                                ? null
                                : _runBulkCheck,
                            style: ElevatedButton.styleFrom(
                              minimumSize: const Size.fromHeight(48),
                            ),
                            icon: const Icon(
                              Icons.fact_check_outlined,
                              size: 18,
                            ),
                            label: Text(
                              'Auto Check ${_selectedTargets.length} '
                              'BOID${_selectedTargets.length == 1 ? '' : 's'}',
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLoading(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 28),
    child: Center(
      child: Column(
        children: [
          const AppSpinner(size: 26),
          const SizedBox(height: 12),
          Text(
            'Opening CDSC portal in hidden WebView...',
            style: TextStyle(fontSize: 12.5, color: context.appInkMuted),
          ),
        ],
      ),
    ),
  );

  Widget _buildError(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: context.appErrorLight,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.error_outline_rounded, size: 18, color: context.appError),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Could not start auto check',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: context.appError,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          _error ?? 'Unknown error',
          style: TextStyle(
            fontSize: 12,
            height: 1.35,
            color: context.appError,
          ),
        ),
        if (widget.ocrEngine == null && widget.runner == null) ...[
          const SizedBox(height: 8),
          Text(
            'Make sure the ONNX CAPTCHA model is bundled at '
            'assets/models/captcha_ocr.onnx and configured in '
            'assets/models/captcha_ocr.json.',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.35,
              color: context.appInkMuted,
            ),
          ),
        ],
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: _loadIssues,
          icon: const Icon(Icons.refresh_rounded, size: 16),
          label: const Text('Retry'),
        ),
      ],
    ),
  );

  List<Widget> _buildContent(BuildContext context) {
    return [
      Text(
        'Result issue',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
          color: context.appInkMuted,
        ),
      ),
      const SizedBox(height: 6),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: context.appSurfaceAlt,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.appBorder),
        ),
        child: DropdownButton<GuestIssue>(
          value: _selectedIssue,
          isExpanded: true,
          hint: Text(
            'Select company',
            style: TextStyle(fontSize: 13, color: context.appInkMuted),
          ),
          underline: const SizedBox.shrink(),
          dropdownColor: context.appSurface,
          onChanged: _running
              ? null
              : (issue) => setState(() {
                  _selectedIssue = issue;
                  _error = null;
                }),
          items: [
            for (final issue in _issues)
              DropdownMenuItem<GuestIssue>(
                value: issue,
                child: Text(
                  issue.scrip.trim().isNotEmpty
                      ? '${issue.name} (${issue.scrip})'
                      : issue.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: context.appInk),
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      Row(
        children: [
          Expanded(
            child: Text(
              'BOIDs to check',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.6,
                color: context.appInkMuted,
              ),
            ),
          ),
          if (!_running && widget.targets.isNotEmpty)
            TextButton(
              onPressed: () {
                setState(() {
                  if (_selectedTargets.length == widget.targets.length) {
                    _selectedTargets.clear();
                  } else {
                    _selectedTargets = {
                      for (var i = 0; i < widget.targets.length; i++) i,
                    };
                  }
                });
              },
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                _selectedTargets.length == widget.targets.length
                    ? 'Clear all'
                    : 'Select all',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
        ],
      ),
      const SizedBox(height: 4),
      if (widget.targets.isEmpty)
        Text(
          'Save a guest BOID or add an account first.',
          style: TextStyle(fontSize: 12.5, color: context.appInkMuted),
        )
      else
        Container(
          decoration: BoxDecoration(
            color: context.appSurfaceAlt,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: context.appBorder),
          ),
          child: Column(
            children: [
              for (var i = 0; i < widget.targets.length; i++) ...[
                if (i > 0) const FlatDivider(),
                _TargetTile(
                  key: ValueKey('bulk-target-$i'),
                  target: widget.targets[i],
                  selected: _selectedTargets.contains(i),
                  result: _resultForTarget(widget.targets[i]),
                  running:
                      _running && identical(_currentTarget, widget.targets[i]),
                  onChanged: _running
                      ? null
                      : (selected) {
                          setState(() {
                            if (selected) {
                              _selectedTargets.add(i);
                            } else {
                              _selectedTargets.remove(i);
                            }
                          });
                        },
                ),
              ],
            ],
          ),
        ),
      if (_results.isNotEmpty) ...[
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: context.appAccentLight,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(Icons.insights_rounded, size: 18, color: context.appAccent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${_results.length} checked · $_allottedCount allotted · '
                  '$_notAllottedCount not allotted'
                  '${_errorCount > 0 ? ' · $_errorCount errors' : ''}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: context.appAccent,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
      if (_running) ...[
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: _total > 0 ? _completed / _total : null,
            minHeight: 5,
            backgroundColor: context.appSurfaceAlt,
            color: context.appAccent,
          ),
        ),
      ],
    ];
  }

  BulkCaptchaCheckResult? _resultForTarget(BulkBoidTarget target) {
    for (final result in _results) {
      if (result.target == target) return result;
    }
    return null;
  }
}

class _TargetTile extends StatelessWidget {
  final BulkBoidTarget target;
  final bool selected;
  final BulkCaptchaCheckResult? result;
  final bool running;
  final ValueChanged<bool>? onChanged;

  const _TargetTile({
    super.key,
    required this.target,
    required this.selected,
    this.result,
    required this.running,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    Widget? trailing;
    if (running) {
      trailing = const AppSpinner(size: 16);
    } else if (result != null) {
      if (result!.hasError) {
        trailing = const StatusBadge(
          label: 'Error',
          type: StatusType.error,
          icon: Icons.error_outline_rounded,
        );
      } else if (result!.isAllotted) {
        final kitta = result!.allottedKitta;
        trailing = StatusBadge(
          label: kitta != null && kitta > 0 ? '$kitta kitta' : 'Allotted',
          type: StatusType.success,
          icon: Icons.check_circle_rounded,
        );
      } else {
        trailing = const StatusBadge(
          label: 'Not allotted',
          type: StatusType.neutral,
        );
      }
    }

    return InkWell(
      onTap: onChanged == null ? null : () => onChanged!(!selected),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 28,
              height: 28,
              child: Checkbox(
                value: selected,
                onChanged: onChanged == null
                    ? null
                    : (value) => onChanged!(value ?? false),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    target.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: context.appInk,
                    ),
                  ),
                  Text(
                    target.maskedBoid,
                    style: TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                      color: context.appInkMuted,
                    ),
                  ),
                  if (result?.displayMessage != null &&
                      (result!.hasError ||
                          result!.displayMessage!.toLowerCase().contains(
                            'captcha',
                          ))) ...[
                    const SizedBox(height: 2),
                    Text(
                      result!.displayMessage!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: result!.hasError
                            ? context.appError
                            : context.appInkMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: trailing,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
