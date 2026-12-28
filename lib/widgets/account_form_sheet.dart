import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:uuid/uuid.dart';
import '../models/account.dart';
import '../models/capital.dart';
import '../services/ipo_api_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import 'shared_widgets.dart';

class AccountFormSheet extends StatefulWidget {
  final Account? account;
  final StorageService storage;

  const AccountFormSheet({super.key, this.account, required this.storage});

  @override
  State<AccountFormSheet> createState() => _AccountFormSheetState();
}

class _AccountFormSheetState extends State<AccountFormSheet> {
  final _formKey = GlobalKey<FormState>();
  final _dpKey = GlobalKey();
  final _auth = LocalAuthentication();
  late final TextEditingController _name;
  late final TextEditingController _boid;
  late final TextEditingController _crn;
  late final TextEditingController _pin;
  late final TextEditingController _username;
  late final TextEditingController _password;

  Capital? _selectedDp;
  List<Capital> _capitals = [];
  bool _loadingCapitals = true;
  late String _demat;

  bool _saving = false;
  bool _showPin = false;
  bool _showPassword = false;
  bool _autoValidate = false;
  bool _dpError = false;
  String? _error;
  String? _status;

  bool get _isEdit => widget.account != null;

  @override
  void initState() {
    super.initState();
    final a = widget.account;
    _name = TextEditingController(text: a?.name ?? '');
    _boid = TextEditingController(text: a?.boid ?? '');
    _crn = TextEditingController(text: a?.crn ?? '');
    _pin = TextEditingController(text: a?.pin ?? '');
    _username = TextEditingController(text: a?.username ?? '');
    _password = TextEditingController(text: a?.password ?? '');
    _demat = a?.demat ?? '';
    // Trigger rebuild when BOID length changes (live digit counter).
    _boid.addListener(() {
      if (mounted) setState(() {});
    });
    _loadCapitals();
  }

  @override
  void dispose() {
    _name.dispose();
    _boid.dispose();
    _crn.dispose();
    _pin.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Capital? _matchDp(List<Capital> capitals) {
    final a = widget.account;
    if (a == null || a.dpClientId.isEmpty) return null;
    for (final c in capitals) {
      if (c.id.toString() == a.dpClientId) return c;
    }
    return Capital(
      id: int.tryParse(a.dpClientId) ?? 0,
      code: '',
      name: a.dpName.isNotEmpty ? a.dpName : 'DP ${a.dpClientId}',
    );
  }

  Future<void> _loadCapitals() async {
    // Seed immediately from cached/offline DP list so the picker opens in 0ms.
    final offline = IpoApiService.instance.offlineCapitals();
    final cachedRaw = widget.storage.getCachedCapitals();
    final seed = (cachedRaw != null && cachedRaw.isNotEmpty)
        ? cachedRaw
            .map(Capital.fromJson)
            .where((c) => c.id != 0 && c.name.isNotEmpty)
            .toList()
        : offline;
    if (mounted) {
      setState(() {
        _capitals = seed.isNotEmpty ? seed : offline;
        _loadingCapitals = false;
        _selectedDp ??= _matchDp(_capitals);
      });
    }

    // Refresh live list from MeroShare in the background without blocking UI.
    try {
      final live = await IpoApiService.instance.fetchCapitals(
        storage: widget.storage,
      );
      if (!mounted || live.isEmpty) return;
      setState(() {
        _capitals = live;
        _selectedDp ??= _matchDp(live);
      });
    } catch (_) {
      // Offline/cached seed remains active.
    }
  }

  Future<void> _pickDp() async {
    if (_loadingCapitals) return;
    final picked = await showModalBottomSheet<Capital>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _DpPickerSheet(
        capitals: _capitals,
        selected: _selectedDp,
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedDp = picked;
        _dpError = false;
      });
    }
  }

  Future<void> _save() async {
    setState(() {
      _autoValidate = true;
      _dpError = _selectedDp == null;
      _error = null;
    });
    final invalid = _formKey.currentState!.validateGranularly();
    if (invalid.isNotEmpty || _selectedDp == null) {
      HapticFeedback.lightImpact();
      final firstInvalidContext =
          invalid.isNotEmpty ? invalid.first.context : null;
      final dpContext = _dpKey.currentContext;
      BuildContext? targetContext = firstInvalidContext;
      if (_selectedDp == null && dpContext != null) {
        if (firstInvalidContext == null) {
          targetContext = dpContext;
        } else {
          final dpBox = dpContext.findRenderObject() as RenderBox?;
          final fieldBox =
              firstInvalidContext.findRenderObject() as RenderBox?;
          if (dpBox != null &&
              fieldBox != null &&
              dpBox.localToGlobal(Offset.zero).dy <
                  fieldBox.localToGlobal(Offset.zero).dy) {
            targetContext = dpContext;
          }
        }
      }
      if (targetContext != null) {
        unawaited(
          Scrollable.ensureVisible(
            targetContext,
            alignment: 0.2,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
          ),
        );
      }
      return;
    }

    setState(() {
      _saving = true;
      _status = 'Verifying with MeroShare…';
    });

    final draft = Account(
      id: widget.account?.id ?? const Uuid().v4(),
      name: _name.text.trim(),
      boid: _boid.text.trim(),
      demat: _demat,
      dpClientId: _selectedDp!.id.toString(),
      dpName: _selectedDp!.name,
      username: _username.text.trim(),
      bankId: widget.account?.bankId ?? '',
      bankName: widget.account?.bankName ?? '',
      crn: _crn.text.trim(),
      pin: _pin.text.trim(),
      password: _password.text,
      isActive: widget.account?.isActive ?? true,
      isVerified: false,
    );

    var popped = false;
    try {
      final previous = widget.account;
      final verified = await IpoApiService.instance.verifyAccount(draft);
      final account = draft.copyWith(
        demat: verified.demat,
        boid: verified.boid,
        bankId: verified.bankId,
        bankName: verified.bankName,
        isVerified: true,
        passwordExpired: verified.passwordExpired,
        accountExpired: verified.accountExpired,
        dematExpired: verified.dematExpired,
      );
      await widget.storage.saveAccount(account);
      if (previous != null &&
          (previous.dpClientId != account.dpClientId ||
              previous.username != account.username)) {
        IpoApiService.instance.invalidateToken(previous);
      }
      if (mounted) {
        setState(() {
          _saving = false;
          _status = null;
        });
        popped = true;
        Navigator.pop(context, account);
      }
    } on SecureStorageException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on WafChallengeException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on IpoApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Verification failed. Check your details and retry.');
      }
    } finally {
      if (!popped && mounted) {
        setState(() {
          _saving = false;
          _status = null;
        });
      }
    }
    if (!popped && mounted && _error != null) HapticFeedback.mediumImpact();
  }

  Future<bool> _authorizeSecretReveal(String label) async {
    if (!widget.storage.biometricEnabled) return true;
    try {
      return await _auth.authenticate(
        localizedReason: 'Authenticate to reveal $label',
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Device authentication not available'),
          ),
        );
      }
      return false;
    }
  }

  Future<void> _togglePasswordVisibility() async {
    if (!_showPassword) {
      final ok = await _authorizeSecretReveal('MeroShare password');
      if (!ok || !mounted) return;
    }
    setState(() => _showPassword = !_showPassword);
  }

  Future<void> _togglePinVisibility() async {
    if (!_showPin) {
      final ok = await _authorizeSecretReveal('MeroShare PIN');
      if (!ok || !mounted) return;
    }
    setState(() => _showPin = !_showPin);
  }

  @override
  Widget build(BuildContext context) {
    final viewInsets = MediaQuery.viewInsetsOf(context).bottom;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.94;

    return PopScope(
      canPop: !_saving,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: AnimatedPadding(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          padding: EdgeInsets.only(bottom: viewInsets),
          child: Container(
            decoration: BoxDecoration(
              color: context.appSurface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(22),
              ),
            ),
            child: SafeArea(
              top: false,
              child: Form(
                key: _formKey,
                autovalidateMode: _autoValidate
                    ? AutovalidateMode.onUserInteraction
                    : AutovalidateMode.disabled,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // ── Handle ────────────────────────────────────────
                      const BottomSheetHandle(),

                      // ── Header ────────────────────────────────────────
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: context.appSurfaceAlt,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              Icons.shield_outlined,
                              size: 20,
                              color: context.appAccent,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _isEdit ? 'Edit account' : 'Add account',
                                  style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: -0.3,
                                    color: context.appInk,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'Credentials are stored encrypted on this device and sent only to MeroShare.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.35,
                                    color: context.appInkMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            onPressed: _saving
                                ? null
                                : () => Navigator.pop(context),
                            icon: Icon(
                              Icons.close_rounded,
                              size: 20,
                              color: context.appInkMuted,
                            ),
                            tooltip: 'Close',
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),

                      // ── Profile ───────────────────────────────────────
                      const SectionHeader(title: 'Profile'),
                      const SizedBox(height: 10),
                      _Field(
                        label: 'Full name',
                        controller: _name,
                        hint: 'e.g. Ram Prasad Sharma',
                        textCapitalization: TextCapitalization.words,
                        textInputAction: TextInputAction.next,
                        inputFormatters: [LengthLimitingTextInputFormatter(60)],
                        validator: (v) {
                          final value = (v ?? '').trim();
                          if (value.isEmpty) return 'Name is required';
                          if (value.length < 2) return 'Name is too short';
                          return null;
                        },
                      ),
                      const SizedBox(height: 12),

                      // ── DP picker ─────────────────────────────────────
                      const _FieldLabel(text: 'Depository participant (DP)'),
                      const SizedBox(height: 6),
                      InkWell(
                        key: _dpKey,
                        onTap: _loadingCapitals ? null : _pickDp,
                        borderRadius: BorderRadius.circular(14),
                        child: InputDecorator(
                          decoration: InputDecoration(
                            errorText: (_dpError && _selectedDp == null)
                                ? 'Select your DP'
                                : null,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 14,
                            ),
                            suffixIcon: _loadingCapitals
                                ? const Padding(
                                    padding: EdgeInsets.all(14),
                                    child: AppSpinner(size: 16),
                                  )
                                : Icon(
                                    Icons.search_rounded,
                                    size: 18,
                                    color: context.appInkMuted,
                                  ),
                          ),
                          child: Text(
                            _selectedDp?.displayLabel ??
                                'Search and select your DP',
                            style: TextStyle(
                              fontSize: 14,
                              color: _selectedDp == null
                                  ? context.appInkLight
                                  : context.appInk,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),

                      // ── Credentials ───────────────────────────────────
                      const SectionHeader(title: 'MeroShare credentials'),
                      const SizedBox(height: 10),
                      _Field(
                        label: 'MeroShare username',
                        controller: _username,
                        hint: 'Your MeroShare login username',
                        textInputAction: TextInputAction.next,
                        autocorrect: false,
                        enableSuggestions: false,
                        inputFormatters: [
                          FilteringTextInputFormatter.deny(RegExp(r'\s')),
                          LengthLimitingTextInputFormatter(40),
                        ],
                        validator: (v) {
                          final value = (v ?? '').trim();
                          if (value.isEmpty) return 'Username is required';
                          return null;
                        },
                      ),
                      const SizedBox(height: 12),

                      // ── Password ──────────────────────────────────────
                      const _FieldLabel(text: 'MeroShare password'),
                      const SizedBox(height: 6),
                      TextFormField(
                        controller: _password,
                        obscureText: !_showPassword,
                        textInputAction: TextInputAction.next,
                        autocorrect: false,
                        enableSuggestions: false,
                        style: TextStyle(fontSize: 14, color: context.appInk),
                        decoration: InputDecoration(
                          hintText: 'MeroShare login password',
                          suffixIcon: IconButton(
                            tooltip: _showPassword
                                ? 'Hide password'
                                : 'Show password',
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            icon: Icon(
                              _showPassword
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              size: 18,
                              color: context.appInkMuted,
                            ),
                            onPressed: _togglePasswordVisibility,
                          ),
                        ),
                        validator: (v) {
                          final value = v ?? '';
                          if (value.isEmpty) return 'Password is required';
                          if (value.length < 4) return 'Password is too short';
                          return null;
                        },
                      ),
                      const SizedBox(height: 12),

                      // ── BOID (optional, auto-fetched on verify) ───────
                      Row(
                        children: [
                          const Expanded(
                            child: _FieldLabel(text: 'BOID number (optional)'),
                          ),
                          const SizedBox(width: 8),
                          AnimatedDefaultTextStyle(
                            duration: const Duration(milliseconds: 150),
                            style: AppTheme.sans(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: _boid.text.length == 8
                                  ? context.appSuccess
                                  : context.appInkLight,
                            ),
                            child: Text('${_boid.text.length}/8'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      TextFormField(
                        controller: _boid,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.next,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(8),
                        ],
                        style: TextStyle(
                          fontSize: 14,
                          color: context.appInk,
                          fontFamily: 'monospace',
                          letterSpacing: 1.5,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Fetched from MeroShare on verify',
                          hintStyle: AppTheme.sans(
                            fontSize: 14,
                            color: context.appInkLight,
                            letterSpacing: 0,
                          ),
                          counterText: '',
                        ),
                        validator: (v) {
                          final value = (v ?? '').trim();
                          if (value.isEmpty) return null; // fetched on verify
                          if (!Account.isValidBoid(value)) {
                            return 'BOID must be exactly 8 digits';
                          }
                          return null;
                        },
                      ),
                      if (Account.isValidDemat(_demat)) ...[
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Icon(
                              Icons.verified_user_outlined,
                              size: 14,
                              color: context.appSuccess,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'DEMAT ending ${_demat.substring(_demat.length - 4)} · verified',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: context.appSuccess,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 12),

                      // ── CRN ───────────────────────────────────────────
                      _Field(
                        label: 'CRN',
                        controller: _crn,
                        hint: 'MeroShare CRN',
                        keyboardType: TextInputType.text,
                        textInputAction: TextInputAction.next,
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                            RegExp(r'[a-zA-Z0-9-]'),
                          ),
                          LengthLimitingTextInputFormatter(24),
                        ],
                        validator: (v) {
                          final value = (v ?? '').trim();
                          if (value.isEmpty) return 'CRN is required';
                          if (value.length < 3) return 'CRN looks too short';
                          return null;
                        },
                      ),
                      const SizedBox(height: 12),

                      // ── PIN ───────────────────────────────────────────
                      const _FieldLabel(text: 'MeroShare PIN'),
                      const SizedBox(height: 6),
                      TextFormField(
                        controller: _pin,
                        obscureText: !_showPin,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.done,
                        onFieldSubmitted: (_) {
                          if (!_saving) _save();
                        },
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(8),
                        ],
                        style: TextStyle(fontSize: 14, color: context.appInk),
                        decoration: InputDecoration(
                          hintText: 'Your transaction PIN',
                          suffixIcon: IconButton(
                            tooltip: _showPin ? 'Hide PIN' : 'Show PIN',
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            icon: Icon(
                              _showPin
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              size: 18,
                              color: context.appInkMuted,
                            ),
                            onPressed: _togglePinVisibility,
                          ),
                        ),
                        validator: (v) {
                          final value = v ?? '';
                          if (value.isEmpty) return 'PIN is required';
                          if (value.length < 4) {
                            return 'PIN must be at least 4 digits';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 20),

                      // ── Security ──────────────────────────────────────
                      const SectionHeader(title: 'Security'),
                      const SizedBox(height: 10),
                      const NoticeBanner(
                        icon: Icons.verified_user_outlined,
                        message:
                            'Verification signs in to MeroShare before saving. Any expired credentials are flagged on the account so you can fix them before applying.',
                      ),

                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        NoticeBanner(
                          icon: Icons.error_outline_rounded,
                          color: context.appError,
                          background: context.appErrorLight,
                          message: _error!,
                        ),
                      ],
                      const SizedBox(height: 18),

                      // ── Save button ───────────────────────────────────
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          onPressed: _saving ? null : _save,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: context.appButton,
                            foregroundColor: context.appOnButton,
                            disabledBackgroundColor: context.appButton
                                .withValues(alpha: 0.78),
                            disabledForegroundColor: context.appOnButton,
                            elevation: 0,
                            shadowColor: Colors.transparent,
                            minimumSize: const Size.fromHeight(50),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          child: _saving
                              ? Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        strokeCap: StrokeCap.round,
                                        color: context.appOnButton,
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Flexible(
                                      child: Text(
                                        _status ?? 'Verifying…',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                )
                              : Text(
                                  _isEdit
                                      ? 'Verify and save changes'
                                      : 'Verify and add account',
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Searchable DP picker ─────────────────────────────────────────────────────

class _DpPickerSheet extends StatefulWidget {
  final List<Capital> capitals;
  final Capital? selected;
  const _DpPickerSheet({required this.capitals, this.selected});

  @override
  State<_DpPickerSheet> createState() => _DpPickerSheetState();
}

class _DpPickerSheetState extends State<_DpPickerSheet> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _query.trim().toLowerCase();
    final filtered = query.isEmpty
        ? widget.capitals
        : widget.capitals.where((c) {
            return c.name.toLowerCase().contains(query) ||
                c.code.toLowerCase().contains(query) ||
                c.id.toString() == query;
          }).toList();

    final media = MediaQuery.of(context);
    final viewInsets = media.viewInsets.bottom;
    final available = media.size.height - viewInsets - media.padding.top;
    final height =
        (available * 0.82).clamp(240.0, media.size.height).toDouble();

    return Padding(
      padding: EdgeInsets.only(bottom: viewInsets),
      child: Container(
        height: height,
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              const BottomSheetHandle(),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Select DP',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.3,
                          color: context.appInk,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TagChip(
                      label: '${filtered.length} of ${widget.capitals.length}',
                      icon: Icons.account_balance_outlined,
                      color: context.appInkMuted,
                      bgColor: context.appSurfaceAlt,
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: TextField(
                  controller: _search,
                  autofocus: true,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: 'Search by bank, capital name or code',
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      size: 18,
                      color: context.appInkMuted,
                    ),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            icon: Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: context.appInkMuted,
                            ),
                            onPressed: () {
                              _search.clear();
                              setState(() => _query = '');
                            },
                          ),
                  ),
                ),
              ),
              Expanded(
                child: filtered.isEmpty
                    ? EmptyState(
                        compact: true,
                        icon: Icons.search_off_rounded,
                        title: 'No matching DP',
                        subtitle: query.isEmpty
                            ? 'The DP list is unavailable right now. Try again later.'
                            : 'Try a different bank, capital name, code or DP ID.',
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(20, 2, 20, 16),
                        itemCount: filtered.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, i) {
                          final c = filtered[i];
                          final isSelected = widget.selected?.id == c.id &&
                              widget.selected?.code == c.code;
                          final br = BorderRadius.circular(16);
                          return Container(
                            constraints: const BoxConstraints(minHeight: 56),
                            decoration: BoxDecoration(
                              color: context.appSurface,
                              borderRadius: br,
                              border: Border.all(
                                color: isSelected
                                    ? context.appSelected
                                    : context.appBorder,
                                width: isSelected ? 1.4 : 1,
                              ),
                            ),
                            child: Material(
                              color: Colors.transparent,
                              borderRadius: br,
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                onTap: () => Navigator.pop(context, c),
                                borderRadius: br,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 38,
                                        height: 38,
                                        decoration: BoxDecoration(
                                          color: context.appSurfaceAlt,
                                          borderRadius:
                                              BorderRadius.circular(12),
                                        ),
                                        child: Icon(
                                          Icons.account_balance_outlined,
                                          size: 18,
                                          color: isSelected
                                              ? context.appAccent
                                              : context.appInkMuted,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              c.name,
                                              style: TextStyle(
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                                color: context.appInk,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              [
                                                if (c.code.isNotEmpty) c.code,
                                                'ID ${c.id}',
                                              ].join(' · '),
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: context.appInkMuted,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (isSelected) ...[
                                        const SizedBox(width: 8),
                                        const CheckMark(selected: true),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Reusable field label ─────────────────────────────────────────────────────

class _FieldLabel extends StatelessWidget {
  final String text;
  const _FieldLabel({required this.text});

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w500,
        color: context.appInk,
      ),
    );
  }
}

// ── Reusable field ────────────────────────────────────────────────────────────

class _Field extends StatelessWidget {
  final String label;
  final TextEditingController controller;
  final String? hint;
  final TextCapitalization textCapitalization;
  final String? Function(String?)? validator;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final bool autocorrect;
  final bool enableSuggestions;
  final List<TextInputFormatter>? inputFormatters;

  const _Field({
    required this.label,
    required this.controller,
    this.hint,
    this.textCapitalization = TextCapitalization.none,
    this.validator,
    this.keyboardType,
    this.textInputAction,
    this.autocorrect = true,
    this.enableSuggestions = true,
    this.inputFormatters,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _FieldLabel(text: label),
        const SizedBox(height: 6),
        TextFormField(
          controller: controller,
          textCapitalization: textCapitalization,
          keyboardType: keyboardType,
          textInputAction: textInputAction,
          autocorrect: autocorrect,
          enableSuggestions: enableSuggestions,
          inputFormatters: inputFormatters,
          style: TextStyle(fontSize: 14, color: context.appInk),
          decoration: InputDecoration(hintText: hint, counterText: ''),
          validator: validator,
        ),
      ],
    );
  }
}
