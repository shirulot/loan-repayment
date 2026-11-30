import 'package:flutter/material.dart';

import 'loan_plan_comparison_totals.dart';
import 'loan_plan_display_row.dart';
import 'loan_plan_formatters.dart';

/// 对选中时的两行做只读比较。页面关闭时由导航栈释放这次比较。
class LoanPlanComparisonPage extends StatefulWidget {
  const LoanPlanComparisonPage({
    super.key,
    required this.first,
    required this.second,
    required this.amountsMasked,
    required this.originalExpectedInterest,
  });

  final LoanPlanDisplayRow first;
  final LoanPlanDisplayRow second;
  final bool amountsMasked;
  final double? originalExpectedInterest;

  @override
  State<LoanPlanComparisonPage> createState() => _LoanPlanComparisonPageState();
}

class _LoanPlanComparisonPageState extends State<LoanPlanComparisonPage> {
  // 比差只保留选定的业务指标，独立于计划表的列设置。
  static const _columns = [
    LoanPlanColumnKey.commercialPayment,
    LoanPlanColumnKey.commercialPrincipal,
    LoanPlanColumnKey.commercialInterest,
    LoanPlanColumnKey.providentPayment,
    LoanPlanColumnKey.providentPrincipal,
    LoanPlanColumnKey.providentInterest,
    LoanPlanColumnKey.totalPayment,
    LoanPlanColumnKey.nextMonthBasePayment,
    LoanPlanColumnKey.commercialBalance,
    LoanPlanColumnKey.providentBalance,
    LoanPlanColumnKey.totalBalance,
  ];

  String? _highlighted;

  /// 金额先按显示精度取到分。
  List<String> _moneyFields(
    String label,
    LoanPlanCellValue a,
    LoanPlanCellValue b,
  ) {
    final masked = widget.amountsMasked;
    final String difference;
    if (masked) {
      difference = '****';
    } else if ((a.amount, b.amount) case (final left?, final right?)) {
      final delta = loanDisplayedDifference(right, left);
      difference = '${delta > 0 ? '+' : ''}${formatLoanMoney(delta)}';
    } else {
      difference = '—';
    }
    return [label, a.display(masked), b.display(masked), difference];
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final first = widget.first;
    final second = widget.second;
    final a = LoanPlanComparisonTotals.through(first);
    final b = LoanPlanComparisonTotals.through(second);
    final from = DateTime.parse('${first.row.month}-01');
    final to = DateTime.parse('${second.row.month}-01');
    final months = (to.year - from.year) * 12 + to.month - from.month;
    final firstRepayment = a.repaymentFields(
      first,
      originalExpectedInterest: widget.originalExpectedInterest,
    );
    final secondRepayment = b.repaymentFields(
      second,
      originalExpectedInterest: widget.originalExpectedInterest,
    );
    final rows = [
      [
        LoanPlanColumnKey.gregorianMonth.label,
        first.row.month,
        second.row.month,
        '${months > 0 ? '+' : ''}$months 个月',
      ],
      _moneyFields(
        '月供利息总额',
        LoanPlanCellValue.money(first.monthlyInterest),
        LoanPlanCellValue.money(second.monthlyInterest),
      ),
      _moneyFields(
        '月供本金合计',
        LoanPlanCellValue.money(first.monthlyPrincipal),
        LoanPlanCellValue.money(second.monthlyPrincipal),
      ),
      _moneyFields(
        '累计利息',
        LoanPlanCellValue.money(a.interest),
        LoanPlanCellValue.money(b.interest),
      ),
      for (final field in firstRepayment.entries)
        _moneyFields(field.key, field.value, secondRepayment[field.key]!),
      for (final column in _columns)
        _moneyFields(
          column.label,
          first.valueFor(column),
          second.valueFor(column),
        ),
    ];
    Widget line(List<String> fields, {bool header = false}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          for (final (i, field) in fields.indexed)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                // 长金额在本格内等比缩小，负号、千分位和小数始终一起显示。
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: i == 0
                      ? AlignmentDirectional.centerStart
                      : AlignmentDirectional.centerEnd,
                  child: Text(
                    field,
                    softWrap: false,
                    maxLines: header ? 2 : 1,
                    textAlign: i == 0 ? TextAlign.start : TextAlign.end,
                    style: TextStyle(
                      fontWeight: header || i == 3 ? FontWeight.w600 : null,
                      color: i == 3 ? colors.primary : null,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('两行比差'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                '第一行  ${widget.first.selectionLabel}\n第二行  ${widget.second.selectionLabel}',
              ),
            ),
            line(const ['字段', '第一行', '第二行', '差额'], header: true),
            const Divider(height: 1),
            Expanded(
              child: ListView.separated(
                itemCount: rows.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final fields = rows[index];
                  final label = fields.first;
                  final selected = _highlighted == label;
                  return Semantics(
                    selected: selected,
                    child: Material(
                      color: selected
                          ? colors.secondaryContainer
                          : Colors.transparent,
                      child: InkWell(
                        onTap: () => setState(
                          () => _highlighted = selected ? null : label,
                        ),
                        child: line(fields),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
