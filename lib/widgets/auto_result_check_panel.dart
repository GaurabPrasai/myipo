import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/captcha_ocr_service.dart';
import '../services/cdsc_bulk_result_service.dart';
import '../services/iporesult_service.dart';
import '../theme/app_theme.dart';
import 'shared_widgets.dart';

/// Inline panel that runs automatic bulk BOID result checks and offers a manual
/// fallback only when loading issues fails or a check encounters errors.
class AutoResultCheckPanel extends StatefulWidget {
  final List<BulkBoidTarget> targets;
  final String? preferredIssueLabel;
  final CaptchaOcrEngine? ocrEngine;
  final CdscPortalClient? portalClient;
  final CdscBulkResultRunner? runner;
  final VoidCallback? onManualCheck;
  final VoidCallback? onAddBoid;
  final void Function(BulkBoidTarget)? onRemoveTarget;
  final bool Function(BulkBoidTarget)? canRemoveTarget;

  const AutoResultCheckPanel({
    super.key,
    required this.targets,
    this.preferredIssueLabel,
    this.ocrEngine,
    this.portalClient,
    this.runner,
    this.onManualCheck,
    this.onAddBoid,
    this.onRemoveTarget,
    this.canRemoveTarget,
  });

  @override
  State<AutoResultCheckPanel> createState() => AutoResultCheckPanelState();
}

class AutoResultCheckPanelState extends State<AutoResultCheckPanel> {
  late final CdscBulkResultRunner _runner;
  late final bool _ownsRunner;

  bool _loadingIssues = false;
  bool _loadFailed = false;
  String? _runError;
  String? _preferredMismatchWarning;
  List<GuestIssue> _issues = [];
  GuestIssue? _selectedIssue;
  final Set<String> _selectedBoids = {};
  Set<String> _knownBoids = {};
  final Map<String, BulkCaptchaCheckResult> _resultsByBoid = {};
  bool _running = false;
  bool _cancelRequested = false;
  int _completed = 0;
  int _total = 0;
  String? _currentBoid;
  String? _autoStartedLabel;
  int _loadGeneration = 0;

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
    _knownBoids = {for (final t in widget.targets) t.boid};
    _selectedBoids.addAll(_knownBoids);
    if (widget.targets.isNotEmpty) {
      _loadingIssues = true;
      unawaited(_loadIssues(initial: true));
    }
  }

  @override
  void didUpdateWidget(covariant AutoResultCheckPanel oldWidget) {
    super.didUpdateWidget(oldWidget);

    final nextBoids = {for (final t in widget.targets) t.boid};
    final addedBoids = nextBoids.difference(_knownBoids);
    _selectedBoids
      ..retainAll(nextBoids)
      ..addAll(addedBoids);
    _resultsByBoid.removeWhere((boid, _) => !nextBoids.contains(boid));
    _knownBoids = nextBoids;

    final oldLabel = (oldWidget.preferredIssueLabel ?? '').trim();
    final newLabel = (widget.preferredIssueLabel ?? '').trim();
    final labelChanged = oldLabel != newLabel;

    if (oldWidget.targets.isEmpty && widget.targets.isNotEmpty) {
      if (_issues.isEmpty && !_loadingIssues) {
        _loadingIssues = true;
        _loadFailed = false;
        unawaited(_loadIssues(initial: true));
      } else if (labelChanged && !_running && _issues.isNotEmpty) {
        _applyPreferredLabelChange(newLabel);
      }
      return;
    }

    if (widget.targets.isEmpty && !_running) {
      _loadGeneration++;
      _loadingIssues = false;
      _runError = null;
      _currentBoid = null;
    }

    if (labelChanged) {
      if (_running) {
        // Finish the in-progress run without swapping companies or auto-starting.
        _autoStartedLabel = newLabel.isEmpty ? null : _normalize(newLabel);
      } else if (!_loadingIssues && _issues.isNotEmpty) {
        _applyPreferredLabelChange(newLabel);
      }
    }
  }

  @override
  void dispose() {
    _cancelRequested = true;
    _loadGeneration++;
    if (_ownsRunner) {
      unawaited(_runner.dispose());
    }
    super.dispose();
  }

  /// Reloads published issues when no check is currently running.
  Future<void> refresh() async {
    if (_running || _loadingIssues || widget.targets.isEmpty) return;
    await _loadIssues();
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

  void _applyPreferredLabelChange(String newLabel) {
    if (newLabel.isEmpty) {
      _preferredMismatchWarning = null;
      _autoStartedLabel = null;
      return;
    }
    final match = _matchPreferredIssue(_issues);
    if (match == null) {
      if (_selectedIssue != null) {
        _selectedIssue = null;
        _resultsByBoid.clear();
        _runError = null;
      }
      _preferredMismatchWarning =
          'Could not find an exact match for "$newLabel" in the published '
          'result list. Pick the company above if it is listed under '
          'another name.';
      return;
    }

    _preferredMismatchWarning = null;
    if (_selectedIssue?.id != match.id) {
      _selectedIssue = match;
      _resultsByBoid.clear();
      _runError = null;
    }
    final normalized = _normalize(newLabel);
    if (_autoStartedLabel != normalized && _selectedBoids.isNotEmpty) {
      _autoStartedLabel = normalized;
      unawaited(
        Future<void>.microtask(() {
          if (mounted && !_running && _selectedIssue?.id == match.id) {
            unawaited(_runBulkCheck());
          }
        }),
      );
    }
  }

  Future<void> _loadIssues({bool initial = false}) async {
    if (!mounted || widget.targets.isEmpty) return;
    final generation = ++_loadGeneration;
    if (!initial) {
      setState(() {
        _loadingIssues = true;
        _loadFailed = false;
        _runError = null;
        _preferredMismatchWarning = null;
      });
    }
    try {
      final loaded = await _runner.loadIssues();
      if (!mounted || generation != _loadGeneration) return;

      final issues = <GuestIssue>[];
      final seenIds = <String>{};
      for (final issue in loaded) {
        if (issue.id.isNotEmpty && seenIds.add(issue.id)) {
          issues.add(issue);
        }
      }

      if (issues.isEmpty) {
        setState(() {
          _loadingIssues = false;
          _loadFailed = false;
          _issues = [];
          _selectedIssue = null;
          _resultsByBoid.clear();
          _preferredMismatchWarning = null;
        });
        return;
      }

      final preferredLabel = (widget.preferredIssueLabel ?? '').trim();
      final preferred = _matchPreferredIssue(issues);
      final previousId = _selectedIssue?.id;
      GuestIssue? nextSelected;
      String? warning;
      var shouldAutoStart = false;

      if (preferredLabel.isEmpty) {
        if (previousId != null) {
          for (final issue in issues) {
            if (issue.id == previousId) {
              nextSelected = issue;
              break;
            }
          }
        }
      } else if (preferred == null) {
        nextSelected = null;
        warning =
            'Could not find an exact match for "$preferredLabel" in the '
            'published result list. Pick the company above if it is listed '
            'under another name.';
      } else {
        nextSelected = preferred;
        final normalized = _normalize(preferredLabel);
        if (_autoStartedLabel != normalized && _selectedBoids.isNotEmpty) {
          _autoStartedLabel = normalized;
          shouldAutoStart = true;
        }
      }

      final companyChanged = nextSelected?.id != previousId;
      setState(() {
        _loadingIssues = false;
        _loadFailed = false;
        _issues = issues;
        _selectedIssue = nextSelected;
        _preferredMismatchWarning = warning;
        if (companyChanged) {
          _resultsByBoid.clear();
          _runError = null;
        }
      });

      if (shouldAutoStart && mounted && !_running) {
        unawaited(_runBulkCheck());
      }
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loadingIssues = false;
        _loadFailed = true;
        _issues = [];
        _selectedIssue = null;
        _resultsByBoid.clear();
        _preferredMismatchWarning = null;
      });
    }
  }

  Future<void> _runBulkCheck({
    List<BulkBoidTarget>? targetsOverride,
    bool clearExistingResults = true,
  }) async {
    final issue = _selectedIssue;
    if (issue == null || _running) return;
    final targets =
        targetsOverride ??
        [
          for (final t in widget.targets)
            if (_selectedBoids.contains(t.boid)) t,
        ];
    if (targets.isEmpty) return;

    final runIssueId = issue.id;
    final targetBoids = {for (final t in targets) t.boid};

    setState(() {
      _running = true;
      _cancelRequested = false;
      _runError = null;
      if (clearExistingResults) {
        _resultsByBoid.clear();
      } else {
        _resultsByBoid.removeWhere((boid, _) => targetBoids.contains(boid));
      }
      _completed = 0;
      _total = targets.length;
      _currentBoid = null;
    });

    try {
      await _runner.checkBulk(
        companyShareId: runIssueId,
        targets: targets,
        onTargetStarted: (_, target) {
          if (!mounted) return;
          setState(() => _currentBoid = target.boid);
        },
        onResult: (completed, total, result) {
          if (!mounted) return;
          setState(() {
            _completed = completed;
            _total = total;
            if (_knownBoids.contains(result.target.boid) &&
                _selectedIssue?.id == runIssueId) {
              _resultsByBoid[result.target.boid] = result;
            }
            _currentBoid = null;
          });
        },
        isCancelled: () => _cancelRequested,
      );
      if (!mounted) return;
      setState(() {
        _running = false;
        _currentBoid = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _currentBoid = null;
        _runError = 'Could not finish checking automatically.';
      });
    }
  }

  Future<void> _retryFailed() async {
    if (_running || _selectedIssue == null) return;
    final failedTargets = <BulkBoidTarget>[
      for (final t in widget.targets)
        if (_resultsByBoid[t.boid]?.hasError == true) t,
    ];
    if (failedTargets.isNotEmpty) {
      await _runBulkCheck(
        targetsOverride: failedTargets,
        clearExistingResults: false,
      );
      return;
    }
    final remainingTargets = <BulkBoidTarget>[
      for (final t in widget.targets)
        if (_selectedBoids.contains(t.boid) &&
            (_resultsByBoid[t.boid] == null ||
                _resultsByBoid[t.boid]!.hasError))
          t,
    ];
    if (remainingTargets.isNotEmpty) {
      await _runBulkCheck(
        targetsOverride: remainingTargets,
        clearExistingResults: false,
      );
    }
  }

  void _stopCheck() {
    if (!_running) return;
    HapticFeedback.selectionClick();
    setState(() => _cancelRequested = true);
  }

  void _onSelectIssueId(String? issueId) {
    if (_running || issueId == null) return;
    GuestIssue? picked;
    for (final issue in _issues) {
      if (issue.id == issueId) {
        picked = issue;
        break;
      }
    }
    if (picked == null || picked.id == _selectedIssue?.id) return;
    HapticFeedback.selectionClick();
    setState(() {
      _selectedIssue = picked;
      _resultsByBoid.clear();
      _runError = null;
      _preferredMismatchWarning = null;
    });
  }

  int get _resultsCount => _resultsByBoid.length;

  int get _allottedCount =>
      _resultsByBoid.values.where((r) => r.isAllotted).length;

  int get _notAllottedCount =>
      _resultsByBoid.values.where((r) => r.result?.isAllotted == false).length;

  int get _errorCount => _resultsByBoid.values.where((r) => r.hasError).length;

  bool get _showManualFallback =>
      !_loadingIssues &&
      !_running &&
      (_loadFailed || _runError != null || _errorCount > 0);

  @override
  Widget build(BuildContext context) {
    if (widget.targets.isEmpty && !_running) {
      return LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight > 36
                  ? constraints.maxHeight - 36
                  : 0,
            ),
            child: Center(
              child: EmptyState(
                icon: Icons.badge_outlined,
                title: 'No BOIDs saved yet',
                subtitle: 'Save a BOID to check IPO results automatically.',
                action: ElevatedButton.icon(
                  onPressed: widget.onAddBoid,
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add BOID'),
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (_loadingIssues) {
      return LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight > 40
                  ? constraints.maxHeight - 40
                  : 0,
            ),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const AppSpinner(size: 28),
                  const SizedBox(height: 12),
                  Text(
                    'Loading published results...',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      color: context.appInkMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (_loadFailed && _issues.isEmpty) {
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        child: _buildFallbackBanner(context),
      );
    }

    if (_issues.isEmpty) {
      return LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight > 40
                  ? constraints.maxHeight - 40
                  : 0,
            ),
            child: Center(
              child: EmptyState(
                icon: Icons.hourglass_empty_rounded,
                title: 'No published results yet',
                subtitle:
                    'Published IPO results will appear here once available.',
                action: OutlinedButton.icon(
                  onPressed: () => _loadIssues(),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Refresh'),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final selectedCount = _selectedBoids.length;
    final canStart = _selectedIssue != null && selectedCount > 0 && !_running;
    final selectedId =
        _selectedIssue != null &&
            _issues.any((i) => i.id == _selectedIssue!.id)
        ? _selectedIssue!.id
        : null;

    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SurfaceCard(
                  radius: 18,
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SectionHeader(title: 'Company'),
                      const SizedBox(height: 10),
                      Container(
                        constraints: const BoxConstraints(minHeight: 48),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: context.appSurfaceAlt,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: context.appBorder),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: selectedId,
                            isExpanded: true,
                            hint: Text(
                              'Select company',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                color: context.appInkMuted,
                              ),
                            ),
                            dropdownColor: context.appSurface,
                            icon: Icon(
                              Icons.keyboard_arrow_down_rounded,
                              color: context.appInkMuted,
                            ),
                            onChanged: _running ? null : _onSelectIssueId,
                            items: [
                              for (final issue in _issues)
                                DropdownMenuItem<String>(
                                  value: issue.id,
                                  child: Text(
                                    issue.scrip.trim().isNotEmpty
                                        ? '${issue.name} (${issue.scrip})'
                                        : issue.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      color: context.appInk,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_preferredMismatchWarning != null) ...[
                  const SizedBox(height: 12),
                  NoticeBanner(
                    icon: Icons.warning_amber_rounded,
                    color: context.appWarning,
                    background: context.appWarningLight,
                    title: 'Company not matched',
                    message: _preferredMismatchWarning!,
                  ),
                ] else if (_selectedIssue == null) ...[
                  const SizedBox(height: 12),
                  NoticeBanner(
                    icon: Icons.info_outline_rounded,
                    color: context.appInkMuted,
                    background: context.appSurfaceAlt,
                    message: 'Select a company above to check your BOIDs.',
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
                if (_resultsCount > 0) ...[
                  const SizedBox(height: 12),
                  SurfaceCard(
                    radius: 16,
                    color: context.appAccentLight,
                    borderColor: context.appAccent.withValues(alpha: 0.22),
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.insights_rounded,
                          size: 18,
                          color: context.appAccent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '$_resultsCount checked · '
                            '$_allottedCount allotted · '
                            '$_notAllottedCount not allotted'
                            '${_errorCount > 0 ? ' · $_errorCount ${_errorCount == 1 ? 'error' : 'errors'}' : ''}',
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.35,
                              fontWeight: FontWeight.w600,
                              color: context.appAccent,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (_showManualFallback) ...[
                  const SizedBox(height: 12),
                  _buildFallbackBanner(context),
                ],
                const SizedBox(height: 16),
                SectionHeader(
                  title: 'BOIDs',
                  trailing: !_running && widget.targets.isNotEmpty
                      ? TextButton(
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            setState(() {
                              if (_selectedBoids.length ==
                                  widget.targets.length) {
                                _selectedBoids.clear();
                              } else {
                                _selectedBoids.addAll(
                                  widget.targets.map((t) => t.boid),
                                );
                              }
                            });
                          },
                          style: TextButton.styleFrom(
                            minimumSize: const Size(44, 44),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: Text(
                            _selectedBoids.length == widget.targets.length
                                ? 'Clear all'
                                : 'Select all',
                          ),
                        )
                      : null,
                ),
                const SizedBox(height: 8),
                SurfaceCard(
                  radius: 18,
                  padding: EdgeInsets.zero,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < widget.targets.length; i++) ...[
                        if (i > 0)
                          const FlatDivider(indent: 14, endIndent: 14),
                        _TargetTile(
                          key: ValueKey('bulk-target-${widget.targets[i].boid}'),
                          target: widget.targets[i],
                          selected: _selectedBoids.contains(
                            widget.targets[i].boid,
                          ),
                          result: _resultsByBoid[widget.targets[i].boid],
                          running:
                              _running &&
                              _currentBoid == widget.targets[i].boid,
                          onChanged: _running
                              ? null
                              : (selected) {
                                  HapticFeedback.selectionClick();
                                  setState(() {
                                    if (selected) {
                                      _selectedBoids.add(
                                        widget.targets[i].boid,
                                      );
                                    } else {
                                      _selectedBoids.remove(
                                        widget.targets[i].boid,
                                      );
                                    }
                                  });
                                },
                          onRemove:
                              !_running &&
                                  widget.onRemoveTarget != null &&
                                  (widget.canRemoveTarget?.call(
                                        widget.targets[i],
                                      ) ??
                                      true)
                              ? () => widget.onRemoveTarget!(widget.targets[i])
                              : null,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        BottomActionBar(
          child: _running
              ? Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: _stopCheck,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(44, 50),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                      ),
                      icon: const Icon(Icons.stop_rounded, size: 18),
                      label: const Text('Stop', maxLines: 1),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: null,
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size(44, 50),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                          disabledBackgroundColor: context.appSurfaceAlt,
                          disabledForegroundColor: context.appInkMuted,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            AppSpinner(size: 15, color: context.appInkMuted),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                'Checking $_completed / $_total',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                )
              : SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: canStart ? () => _runBulkCheck() : null,
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size.fromHeight(50),
                      disabledBackgroundColor: context.appSurfaceAlt,
                      disabledForegroundColor: context.appInkLight,
                    ),
                    icon: const Icon(Icons.fact_check_outlined, size: 18),
                    label: Text(
                      selectedCount == 0
                          ? 'Select BOIDs'
                          : 'Check $selectedCount '
                                'BOID${selectedCount == 1 ? '' : 's'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildFallbackBanner(BuildContext context) {
    final isPerBoidError = !_loadFailed && _errorCount > 0;
    final title = isPerBoidError
        ? (_errorCount == 1
              ? "1 BOID couldn't be checked automatically"
              : "$_errorCount BOIDs couldn't be checked automatically")
        : "Automatic check didn't work";
    final message = _loadFailed
        ? 'Could not load the result list right now. Try again or check manually.'
        : isPerBoidError
        ? 'Try again for the failed ${_errorCount == 1 ? 'BOID' : 'BOIDs'} or check manually.'
        : 'Something went wrong while checking. Try again or check manually.';

    final fg = context.appError;
    final bg = context.appErrorLight;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: fg.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.error_outline_rounded, size: 18, color: fg),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: fg,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      message,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: fg,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _loadFailed ? () => _loadIssues() : _retryFailed,
                style: OutlinedButton.styleFrom(
                  foregroundColor: fg,
                  side: BorderSide(color: fg.withValues(alpha: 0.4)),
                  minimumSize: const Size(44, 44),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                ),
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('Try again'),
              ),
              if (widget.onManualCheck != null)
                ElevatedButton.icon(
                  onPressed: widget.onManualCheck,
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                  ),
                  icon: const Icon(Icons.open_in_browser_rounded, size: 17),
                  label: const Text('Check manually'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

String? _plainTargetMessage(BulkCaptchaCheckResult? result) {
  if (result == null) return null;
  final raw = result.displayMessage?.trim();
  if (raw == null || raw.isEmpty) return null;
  final lower = raw.toLowerCase();
  final hasTechnicalJargon =
      lower.contains('onnx') ||
      lower.contains('webview') ||
      lower.contains('ocr') ||
      lower.contains('assets/models') ||
      lower.contains('captcha_ocr');
  if (hasTechnicalJargon) {
    return result.hasError ? 'Could not check this BOID automatically.' : null;
  }
  if (result.hasError || lower.contains('captcha')) {
    return raw;
  }
  return null;
}

class _TargetTile extends StatelessWidget {
  final BulkBoidTarget target;
  final bool selected;
  final BulkCaptchaCheckResult? result;
  final bool running;
  final ValueChanged<bool>? onChanged;
  final VoidCallback? onRemove;

  const _TargetTile({
    super.key,
    required this.target,
    required this.selected,
    this.result,
    required this.running,
    required this.onChanged,
    this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    Widget? badge;
    if (running) {
      badge = const AppSpinner(size: 16);
    } else if (result != null) {
      if (result!.hasError) {
        badge = const StatusBadge(
          label: 'Error',
          type: StatusType.error,
          icon: Icons.error_outline_rounded,
        );
      } else if (result!.isAllotted) {
        final kitta = result!.allottedKitta;
        badge = StatusBadge(
          label: kitta != null && kitta > 0 ? '$kitta kitta' : 'Allotted',
          type: StatusType.success,
          icon: Icons.check_circle_rounded,
        );
      } else {
        badge = const StatusBadge(
          label: 'Not allotted',
          type: StatusType.neutral,
        );
      }
    }

    final detailMessage = _plainTargetMessage(result);

    return Semantics(
      checked: selected,
      enabled: onChanged != null,
      child: InkWell(
        onTap: onChanged == null ? null : () => onChanged!(!selected),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              14,
              10,
              onRemove != null ? 4 : 14,
              10,
            ),
            child: Row(
              children: [
                CheckMark(selected: selected, enabled: onChanged != null),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              target.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: context.appInk,
                              ),
                            ),
                          ),
                          if (badge != null) ...[
                            const SizedBox(width: 8),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 116),
                              child: badge,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        target.maskedBoid,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontFamily: 'monospace',
                          color: context.appInkMuted,
                        ),
                      ),
                      if (detailMessage != null) ...[
                        const SizedBox(height: 3),
                        Text(
                          detailMessage,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.3,
                            color: result!.hasError
                                ? context.appError
                                : context.appInkMuted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (onRemove != null)
                  IconButton(
                    tooltip: 'Remove ${target.label}',
                    onPressed: onRemove,
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    icon: Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: context.appInkMuted,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
