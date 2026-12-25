import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import '../models/account.dart';
import '../services/credential_store.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';

class AccountFormSheet extends StatefulWidget {
  final Account? account;
  final StorageService storage;

  const AccountFormSheet({super.key, this.account, required this.storage});

  @override
  State<AccountFormSheet> createState() => _AccountFormSheetState();
}

class _AccountFormSheetState extends State<AccountFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _boid;
  late final TextEditingController _crn;
  late final TextEditingController _pin;
  final _password = TextEditingController();
  String _bankId = '';
  bool _saving = false;
  bool _showPin = false;
  bool _showPassword = false;
  bool _hasPassword = false;
  bool _autoValidate = false;

  bool get _isEdit => widget.account != null;

  // 20 Nepali banks sorted alphabetically
  static const List<(String, String)> _banks = [
    ('EBL',    'Everest Bank'),
    ('GLOBAL', 'Global IME Bank'),
    ('HBL',    'Himalayan Bank'),
    ('KUMARI', 'Kumari Bank'),
    ('LAXMI',  'Laxmi Sunrise Bank'),
    ('MBL',    'Machhapuchchhre Bank'),
    ('MEGA',   'Mega Bank'),
    ('NABIL',  'Nabil Bank'),
    ('NBL',    'Nepal Bank'),
    ('NBBL',   'Nepal Bangladesh Bank'),
    ('NIC',    'NIC Asia Bank'),
    ('NMB',    'NMB Bank'),
    ('NCCB',   'NCC Bank'),
    ('PCBL',   'Prime Commercial Bank'),
    ('PRVU',   'Prabhu Bank'),
    ('RBB',    'Rastriya Banijya Bank'),
    ('SABL',   'Siddhartha Bank'),
    ('SANIMA', 'Sanima Bank'),
    ('SBI',    'Nepal SBI Bank'),
    ('SCBL',   'Standard Chartered'),
  ];

  @override
  void initState() {
    super.initState();
    final a = widget.account;
    _name    = TextEditingController(text: a?.name    ?? '');
    _boid    = TextEditingController(text: a?.boid    ?? '');
    _crn     = TextEditingController(text: a?.crn     ?? '');
    _pin     = TextEditingController(text: a?.pin     ?? '');
    _bankId  = a?.bankId ?? '';
    if (a != null) {
      CredentialStore.instance.readPassword(a.id).then((saved) {
        if (mounted) setState(() => _hasPassword = saved != null);
      });
    }
    // Trigger rebuild when BOID length changes (for live counter)
    _boid.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    _boid.dispose();
    _crn.dispose();
    _pin.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _autoValidate = true);
    if (!_formKey.currentState!.validate()) {
      HapticFeedback.lightImpact();
      return;
    }
    if (_bankId.isEmpty) {
      HapticFeedback.lightImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select a bank')),
      );
      return;
    }
    setState(() => _saving = true);
    final account = Account(
      id:      widget.account?.id ?? const Uuid().v4(),
      name:    _name.text.trim(),
      boid:    _boid.text.trim(),
      crn:     _crn.text.trim(),
      pin:     _pin.text.trim(),
      bankId:  _bankId,
    );
    await widget.storage.saveAccount(account);
    if (_password.text.isNotEmpty) {
      try {
        await CredentialStore.instance
            .savePassword(account.id, _password.text);
      } catch (_) {
        if (!mounted) return;
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save the password')),
        );
        return;
      }
    }
    if (mounted) Navigator.pop(context, account);
  }

  @override
  Widget build(BuildContext context) {
    final viewInsets = MediaQuery.of(context).viewInsets.bottom;
    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + viewInsets),
      child: Form(
        key: _formKey,
        autovalidateMode: _autoValidate
            ? AutovalidateMode.onUserInteraction
            : AutovalidateMode.disabled,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Handle ──────────────────────────────────────────────
              Center(
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 12),
                  width: 36, height: 4,
                  decoration: BoxDecoration(
                    color: context.appBorder,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),

              // ── Header ──────────────────────────────────────────────
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _isEdit ? 'Edit Account' : 'Add Account',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: context.appInk,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Icon(Icons.lock_outline, size: 11,
                                color: context.appInkLight),
                            SizedBox(width: 4),
                            Text(
                              'Stored on your device only',
                              style: TextStyle(
                                  fontSize: 11, color: context.appInkLight),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // ── Name ────────────────────────────────────────────────
              _Field(
                label: 'Full Name',
                controller: _name,
                hint: 'e.g. Ram Prasad Sharma',
                textCapitalization: TextCapitalization.words,
                inputFormatters: [LengthLimitingTextInputFormatter(60)],
                validator: (v) {
                  final value = (v ?? '').trim();
                  if (value.isEmpty) return 'Name is required';
                  if (value.length < 2) return 'Name is too short';
                  return null;
                },
              ),
              const SizedBox(height: 14),

              // ── BOID with live digit counter ─────────────────────────
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'BOID Number',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: context.appInk,
                        ),
                      ),
                      AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 150),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: _boid.text.length == 16
                              ? context.appSuccess
                              : context.appInkLight,
                        ),
                        child: Text('${_boid.text.length}/16'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TextFormField(
                    controller: _boid,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(16),
                    ],
                    maxLength: 16,
                    style: TextStyle(
                      fontSize: 14,
                      color: context.appInk,
                      fontFamily: 'monospace',
                      letterSpacing: 1.5,
                    ),
                    decoration: const InputDecoration(
                      hintText: '1301234567890123',
                      counterText: '',
                    ),
                    validator: (v) {
                      if ((v ?? '').isEmpty) return 'BOID is required';
                      if (v!.length != 16) return 'BOID must be exactly 16 digits';
                      if (!v.startsWith('130')) return 'BOID must start with 130';
                      return null;
                    },
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // ── CRN ────────────────────────────────────────────────
              _Field(
                label: 'CRN',
                controller: _crn,
                hint: 'MeroShare CRN',
                keyboardType: TextInputType.text,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z0-9-]')),
                  LengthLimitingTextInputFormatter(24),
                ],
                validator: (v) {
                  final value = (v ?? '').trim();
                  if (value.isEmpty) return 'CRN is required';
                  if (value.length < 3) return 'CRN looks too short';
                  return null;
                },
              ),
              const SizedBox(height: 14),

              // ── PIN ────────────────────────────────────────────────
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'MeroShare PIN',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: context.appInk),
                  ),
                  const SizedBox(height: 6),
                  TextFormField(
                    controller: _pin,
                    obscureText: !_showPin,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(8),
                    ],
                    style: TextStyle(fontSize: 14, color: context.appInk),
                    decoration: InputDecoration(
                      hintText: '••••••',
                      suffixIcon: IconButton(
                        icon: Icon(
                          _showPin
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 18,
                          color: context.appInkMuted,
                        ),
                        onPressed: () =>
                            setState(() => _showPin = !_showPin),
                      ),
                    ),
                    validator: (v) {
                      final value = v ?? '';
                      if (value.isEmpty) return 'PIN is required';
                      if (value.length < 4) return 'PIN must be at least 4 digits';
                      return null;
                    },
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // ── MeroShare password ─────────────────────────────────
              Text(
                'MeroShare Password',
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: context.appInk),
              ),
              const SizedBox(height: 6),
              TextFormField(
                controller: _password,
                obscureText: !_showPassword,
                autocorrect: false,
                enableSuggestions: false,
                style: TextStyle(fontSize: 14, color: context.appInk),
                decoration: InputDecoration(
                  hintText: _hasPassword
                      ? 'Saved. Type to replace it'
                      : 'Needed to check results',
                  helperText: 'Encrypted on this device',
                  suffixIcon: IconButton(
                    icon: Icon(
                      _showPassword
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 18,
                      color: context.appInkMuted,
                    ),
                    onPressed: () =>
                        setState(() => _showPassword = !_showPassword),
                  ),
                ),
              ),
              const SizedBox(height: 14),

              // ── Bank dropdown ────────────────────────────────────────
              Text(
                'Bank',
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: context.appInk),
              ),
              const SizedBox(height: 6),
              DropdownButtonFormField<String>(
                initialValue: _bankId.isEmpty ? null : _bankId,
                isExpanded: true,
                decoration: InputDecoration(
                  hintText: 'Select bank',
                  contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 13),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: context.appBorder),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: context.appBorder),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide:
                        BorderSide(color: context.appAccent, width: 1.5),
                  ),
                  filled: true,
                  fillColor: context.appSurfaceAlt,
                ),
                items: _banks
                    .map((b) => DropdownMenuItem(
                          value: b.$1,
                          child: Text(
                            b.$2,
                            style: TextStyle(
                                fontSize: 14, color: context.appInk),
                          ),
                        ))
                    .toList(),
                onChanged: (v) => setState(() => _bankId = v ?? ''),
                validator: (v) =>
                    (v == null || v.isEmpty) ? 'Select a bank' : null,
              ),
              const SizedBox(height: 14),

              // ── Save button ──────────────────────────────────────────
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _saving ? null : _save,
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : Text(_isEdit ? 'Save Changes' : 'Add Account'),
                ),
              ),
            ],
          ),
        ),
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
  final List<TextInputFormatter>? inputFormatters;
  final int? maxLength;

  const _Field({
    required this.label,
    required this.controller,
    this.hint,
    this.textCapitalization = TextCapitalization.none,
    this.validator,
    this.keyboardType,
    this.inputFormatters,
    this.maxLength,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: context.appInk),
        ),
        const SizedBox(height: 6),
        TextFormField(
          controller: controller,
          textCapitalization: textCapitalization,
          keyboardType: keyboardType,
          inputFormatters: inputFormatters,
          maxLength: maxLength,
          style: TextStyle(fontSize: 14, color: context.appInk),
          decoration: InputDecoration(hintText: hint, counterText: ''),
          validator: validator,
        ),
      ],
    );
  }
}
