import 'package:flutter/material.dart';

import '../../../../domain/services/loan_calculator.dart';
import '../../loan/views/loan_plan_formatters.dart';
import 'calendar_date_formatters.dart';

/// 日历金额区分账期内累计扣款与按日末余额测算的基础月供。
class CalendarLoanStatusSheet extends StatelessWidget {
  const CalendarLoanStatusSheet({
    super.key,
    required this.date,
    required this.status,
    required this.amountsMasked,
  });

  final DateTime date;
  final LoanDayStatus? status;
  final bool amountsMasked;

  String _money(double? value) => value == null
      ? '—'
      : '¥${formatLoanMoneyProtected(value, masked: amountsMasked)}';

  @override
  Widget build(BuildContext context) {
    final snapshot = status;
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('当日贷款状态', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text('${formatCalendarGregorianDate(date)} · 日末'),
            if (snapshot == null) ...[
              const SizedBox(height: 16),
              const Text('该日期暂无可用的贷款计划或账单。'),
            ] else ...[
              const SizedBox(height: 4),
              Text(snapshot.isArchived ? '依据历史账单和补录记录' : '依据还款计划测算'),
              if (snapshot.hasEstimatedDates)
                const Text('缺少实扣日的月供按日历规则估算，未填写日期的提前还款按月底估算。'),
              const SizedBox(height: 16),
              _metric(
                '剩余本金合计',
                snapshot.commercial.principal + snapshot.provident.principal,
              ),
              _metric('商贷剩余本金', snapshot.commercial.principal),
              _metric('公积金剩余本金', snapshot.provident.principal),
              const Divider(),
              _metric(
                '当月截至当日累计月供',
                snapshot.commercial.monthlyDebited +
                    snapshot.provident.monthlyDebited,
              ),
              _metric('商贷累计月供', snapshot.commercial.monthlyDebited),
              _metric('公积金累计月供', snapshot.provident.monthlyDebited),
              _metric('当月累计提前归还本金', snapshot.prepaidPrincipal),
              const Divider(),
              _metric('按日末余额估算的基础月供', _combinedEstimate(snapshot)),
              _metric('商贷基础月供', snapshot.commercial.estimatedMonthlyPayment),
              _metric('公积金基础月供', snapshot.provident.estimatedMonthlyPayment),
              const SizedBox(height: 8),
              const Text('基础月供按普通月息估算，转息及实际扣款金额以银行账单为准。'),
            ],
          ],
        ),
      ),
    );
  }

  double? _combinedEstimate(LoanDayStatus snapshot) {
    final commercial = snapshot.commercial.estimatedMonthlyPayment;
    final provident = snapshot.provident.estimatedMonthlyPayment;
    return commercial == null || provident == null
        ? null
        : commercial + provident;
  }

  Widget _metric(String label, double? amount) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        const SizedBox(width: 12),
        Flexible(child: Text(_money(amount), textAlign: TextAlign.end)),
      ],
    ),
  );
}
