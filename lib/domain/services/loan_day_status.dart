part of 'loan_calculator.dart';

/// 日期维度的余额，以及截至该日、本自然月累计发生的扣款。
class LoanDayStatus {
  const LoanDayStatus({
    required this.commercial,
    required this.provident,
    required this.prepaidPrincipal,
    required this.isArchived,
    required this.hasEstimatedDates,
  });

  final LoanDayAmounts commercial;
  final LoanDayAmounts provident;
  final double prepaidPrincipal;
  final bool isArchived;
  final bool hasEstimatedDates;
}

typedef LoanDayAmounts = ({
  double principal,
  double monthlyDebited,
  double? estimatedMonthlyPayment,
});

extension LoanDayStatusCalculation on LoanCalculator {
  /// 从所属账期的期初余额出发，仅扣除截至选中日的本金。
  /// 上期顺延的扣款虽然已计入本期的计划期初，实际日期未到时仍需加回。
  LoanDayStatus? dayStatus(
    List<LoanPlanRow> rows,
    DateTime date, {
    required ({DateTime date, bool estimated}) Function(
      LoanPlanRow row,
      bool commercial,
    )
    paymentDate,
  }) {
    final month = _monthAt(date, 0);
    final cutoff = DateTime(date.year, date.month, date.day + 1);
    final monthStart = DateTime(date.year, date.month);
    final index = rows.lastIndexWhere((row) => row.month.compareTo(month) <= 0);
    if (index < 0) return null;
    final basisRow = rows[index];
    final inPlanMonth = basisRow.month == month;
    // 结清后仍可查零余额；计划中断且尚欠本金时没有下一账期可供推算。
    if (!inPlanMonth && basisRow.totalBalance >= 0.01) return null;
    var commercial = inPlanMonth
        ? basisRow.commercialOpening
        : basisRow.commercialClosing;
    var provident = inPlanMonth
        ? basisRow.providentOpening
        : basisRow.providentClosing;
    var commercialDebited = 0.0;
    var providentDebited = 0.0;
    var prepaid = 0.0;
    var estimatedDates = false;
    final basis = basisRow.remainingRepaymentBasis;
    var commercialTerms = basis?.terms ?? basisRow.remainingTerms;
    var providentTerms = commercialTerms;

    // 规则最多向后查找 93 天，回看四个账期覆盖跨月顺延。
    final earliestMonth = _monthAt(date, -4);
    for (
      var i = index;
      i >= 0 && rows[i].month.compareTo(earliestMonth) >= 0;
      i--
    ) {
      final row = rows[i];
      final appliesToOpening = i == index && inPlanMonth;
      final normal = _dayNormalPayment(row);
      for (final isCommercial in [true, false]) {
        final principal = isCommercial
            ? normal.commercialPrincipal
            : normal.providentPrincipal;
        final amount = isCommercial
            ? normal.commercialPayment
            : normal.providentPayment;
        if (amount <= 0) continue;
        final timing = paymentDate(row, isCommercial);
        final posted = timing.date.isBefore(cutoff);
        final thisMonth = !timing.date.isBefore(monthStart);
        if (appliesToOpening || thisMonth) {
          estimatedDates |= timing.estimated;
        }
        final adjustment = appliesToOpening
            ? (posted ? -principal : 0.0)
            : (posted ? 0.0 : principal);
        if (isCommercial) {
          commercial += adjustment;
          if (posted && thisMonth) commercialDebited += amount;
          if (!posted && principal > 0) commercialTerms++;
        } else {
          provident += adjustment;
          if (posted && thisMonth) providentDebited += amount;
          if (!posted && principal > 0) providentTerms++;
        }
      }

      // 账单的商贷与公积金拆分以逐笔余额为准，不能按商贷优先重新分摊。
      if (!appliesToOpening) continue;
      var previousCommercial =
          row.commercialOpening - normal.commercialPrincipal;
      var previousProvident = row.providentOpening - normal.providentPrincipal;
      for (final transaction in row.prepaymentDetails) {
        final commercialPart =
            previousCommercial - transaction.commercialClosing;
        final providentPart = previousProvident - transaction.providentClosing;
        previousCommercial = transaction.commercialClosing;
        previousProvident = transaction.providentClosing;
        final transactionDate = LoanPlanConfig.parseLoanStartDate(
          transaction.repaymentDate ?? '',
        );
        estimatedDates |= transactionDate == null;
        // 缺日期的月度提前金额只在月底的测算状态中计入。
        final when = transactionDate ?? DateTime(date.year, date.month + 1, 0);
        if (!when.isBefore(cutoff)) continue;
        commercial -= commercialPart;
        provident -= providentPart;
        prepaid += transaction.amount;
      }
    }

    LoanDayAmounts amounts(
      double principal,
      double debited,
      int terms,
      bool isCommercial,
    ) {
      final balance = math.max(0.0, principal);
      return (
        principal: balance,
        monthlyDebited: debited,
        estimatedMonthlyPayment: balance < 0.005
            ? 0.0
            : basis == null || terms <= 0
            ? null
            : _baseMonthlyPayment(
                commercialOpening: isCommercial ? balance : 0,
                providentOpening: isCommercial ? 0 : balance,
                remainingTerms: terms,
                config: basis.config,
              ),
      );
    }

    return LoanDayStatus(
      commercial: amounts(commercial, commercialDebited, commercialTerms, true),
      provident: amounts(provident, providentDebited, providentTerms, false),
      prepaidPrincipal: prepaid,
      isArchived: inPlanMonth && basisRow.isArchived,
      hasEstimatedDates: estimatedDates,
    );
  }
}

_NormalPayment _dayNormalPayment(LoanPlanRow row) {
  // 历史直接使用归档月供。预测校准月可能由第一笔明细承载月供。
  final first = row.prepaymentDetails.firstOrNull;
  if (!row.isArchived && first != null && first.hasNormalPaymentBefore) {
    return _NormalPayment(
      commercialPrincipal: first.commercialPrincipalBefore,
      commercialInterest: first.commercialInterestBefore,
      providentPrincipal: first.providentPrincipalBefore,
      providentInterest: first.providentInterestBefore,
    );
  }
  return _NormalPayment(
    commercialPrincipal: row.commercialPrincipal,
    commercialInterest: row.commercialInterest,
    providentPrincipal: row.providentPrincipal,
    providentInterest: row.providentInterest,
  );
}
