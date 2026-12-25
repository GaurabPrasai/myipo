import 'package:flutter/material.dart';
import '../models/account.dart';
import '../models/ipo.dart';
import '../theme/app_theme.dart';
import 'shared_widgets.dart';

/// Accounts whose check gave no allotment decision, because they never applied,
/// the result is not out yet or the check failed, grouped with a total for each group.
class UndecidedResults extends StatelessWidget {
  final List<Account> accounts;
  final Map<String, IpoResult> results;

  const UndecidedResults({
    super.key,
    required this.accounts,
    required this.results,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _group(
          context,
          IpoOutcome.didNotApply,
          'Did not apply',
          context.appInkMuted,
        ),
        _group(
          context,
          IpoOutcome.pending,
          'Result pending',
          context.appInkMuted,
        ),
        _group(
          context,
          IpoOutcome.checkFailed,
          'Check failed',
          context.appWarning,
        ),
      ],
    );
  }

  Widget _group(
    BuildContext context,
    IpoOutcome outcome,
    String label,
    Color color,
  ) {
    final group = accounts
        .where((a) => results[a.id]?.outcome == outcome)
        .toList();
    if (group.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      child: Column(
        children: [
          SectionHeader(
            title: label,
            trailing: Text(
              '${group.length}',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
          for (final a in group)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  AppAvatar(name: a.name, size: 32),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      a.name,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: context.appInk,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: color,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
