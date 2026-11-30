import '../../../../domain/services/loan_calculator.dart';
import 'loan_plan_display_row.dart';
import 'loan_plan_formatters.dart';

/// 从计划首行累计到选中交易（含本笔），历史与预测共用计划表的顺序。
class LoanPlanComparisonTotals {
  const LoanPlanComparisonTotals._(this.interest, this.principal);

  final double interest;

  /// 已归还的月供本金与提前还款本金。
  final double principal;

  double get repayment => principal + interest;

  /// 比差与月详情共享同一组金额。先分别取到分，再相加，使总额可按屏幕金额核对。
  Map<String, LoanPlanCellValue> repaymentFields(
    LoanPlanDisplayRow line, {
    required double? originalExpectedInterest,
  }) {
    final remaining = const LoanCalculator().expectedRemainingRepayment(
      line.row,
      transaction: line.prepayment,
    );
    // 同月多笔取本笔后的余额；结清时沿用预测结果 0，避免不足一分的尾差。
    final remainingPrincipal =
        line.prepayment?.totalBalance ?? line.row.totalBalance;
    final remainingInterest = remaining == null || remaining == 0
        ? remaining
        : loanDisplayedDifference(remaining, remainingPrincipal);
    // 已计入的利息包含提前还款日利息，与后续正常月供的利息分开累计。
    final totalInterest = remainingInterest == null
        ? null
        : loanDisplayedAmount(interest) + remainingInterest;
    // 两行共用放款前的基准；本行预期总利息已合并累计利息与剩余利息。
    final savedInterest =
        originalExpectedInterest == null || totalInterest == null
        ? null
        : loanDisplayedDifference(originalExpectedInterest, totalInterest);
    final expected = remaining == null
        ? null
        : loanDisplayedAmount(repayment) + loanDisplayedAmount(remaining);
    return {
      '已还金额（不含利息）': LoanPlanCellValue.money(principal),
      '已还金额（含利息）': LoanPlanCellValue.money(repayment),
      '剩余总金额': LoanPlanCellValue.money(remaining),
      '预期剩余利息': LoanPlanCellValue.money(remainingInterest),
      '预期总利息': LoanPlanCellValue.money(totalInterest),
      '节省利息': LoanPlanCellValue.money(savedInterest),
      '预期总还款额': LoanPlanCellValue.money(expected),
    };
  }

  factory LoanPlanComparisonTotals.through(LoanPlanDisplayRow selected) {
    var interest = 0.0;
    var principal = 0.0;
    for (
      LoanPlanDisplayRow? line = selected;
      line != null;
      line = line.previous
    ) {
      final row = line.row;
      final detail = line.prepayment;
      if (line.isPrimary) {
        // 同月首笔可能承载校准月唯一的正常月供，后续各笔的月供只是预览。
        final paid = detail?.hasNormalPaymentBefore == true ? detail : null;
        interest +=
            (paid?.commercialInterestBefore ?? row.commercialInterest) +
            (paid?.providentInterestBefore ?? row.providentInterest);
        principal +=
            (paid?.commercialPrincipalBefore ?? row.commercialPrincipal) +
            (paid?.providentPrincipalBefore ?? row.providentPrincipal);
      }
      principal += detail?.amount ?? row.usedPrepayment;
      interest += detail?.interestForPlan ?? row.prepaymentInterestForPlan;
    }
    return LoanPlanComparisonTotals._(interest, principal);
  }
}
