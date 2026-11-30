import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:lunar/lunar.dart';

import '../../../../data/services/loan_cache_service.dart';
import '../../../../domain/models/loan_models.dart';
import '../../../../domain/models/loan_payment_history.dart';
import '../../../../domain/services/loan_calculator.dart';

/// A numeric calculator reference that may retain its source expression.
class CalculatorReference {
  const CalculatorReference({
    required this.label,
    required this.value,
    this.expression,
    this.isHomeSummary = false,
    this.isPlanValue = false,
    this.searchKeywords = const [],
  });

  final String label;
  final double value;
  final String? expression;
  final bool isHomeSummary;
  final bool isPlanValue;
  final List<String> searchKeywords;
}

class LoanPlannerViewModel extends ChangeNotifier {
  LoanPlannerViewModel({
    LoanCalculator? calculator,
    LoanCacheService? cacheService,
    LoanPlanConfig initialConfig = const LoanPlanConfig(),
  }) : _calculator = calculator ?? const LoanCalculator(),
       _cacheService = cacheService ?? const LoanCacheService(),
       _config = initialConfig {
    _recalculate();
  }

  final LoanCalculator _calculator;
  final LoanCacheService _cacheService;
  LoanPlanConfig _config;
  final Map<String, double?> _actualPrepayments = <String, double?>{};
  List<LoanPaymentHistory> _paymentHistory = const [];
  LoanInitialBalance? _recordedInitialBalance;
  List<LoanPlanRow> _rows = const <LoanPlanRow>[];
  Future<void> _pendingSave = Future<void>.value();
  bool _amountsMasked = false;
  bool _writingImport = false;
  String? _historyError;
  String? get historyError => _historyError;
  final List<CalculatorReference> _temporaryCalculatorReferences = [];
  var _nextTemporaryCalculatorReference = 1;
  var _calculatorExpression = '';

  LoanPlanConfig get config => _config;
  List<LoanPlanRow> get rows => _rows;
  Map<String, double?> get actualPrepayments =>
      Map.unmodifiable(_actualPrepayments);
  List<LoanPaymentHistory> get paymentHistory => _paymentHistory;

  /// 设置页展示和预测同源的最近账单结算余额。
  LoanPlanRow? get latestArchivedRow =>
      _rows.where((row) => row.isArchived).lastOrNull;

  /// 已确认或手动保存的初期贷款信息，单独随备份保存。
  LoanInitialBalance? get recordedInitialBalance => _recordedInitialBalance;

  /// 兼容尚未保存初期信息的旧计划，沿用原有显示金额。
  LoanInitialBalance get initialBalance =>
      _recordedInitialBalance ??
      LoanInitialBalance(
        commercial: _config.commercialOpeningBalance,
        provident: _config.providentOpeningBalance,
      );

  /// 已保存的初期本金优先，旧计划从最早一期扣款前的本金估算。
  double? get originalExpectedInterest {
    final first = _rows.firstOrNull;
    if (first == null) return null;
    final opening =
        _recordedInitialBalance ??
        LoanInitialBalance(
          commercial: first.commercialOpening,
          provident: first.providentOpening,
        );
    return _calculator.originalExpectedInterest(_config, opening, first);
  }

  /// 首页、计划表和日历共同使用已按账单期末余额接续的还款计划。
  List<LoanPlanRow> get planRows => _rows;

  /// 仅用于当前界面展示，避免将隐私显示偏好写入贷款数据缓存。
  bool get amountsMasked => _amountsMasked;

  /// 向界面暴露与还款计划一致的计算日期，避免预览使用另一套时钟。
  DateTime get calculationDate => _calculator.calculationDate;

  /// 预约还款从还款日的下一天开始视为已结清；显式状态仍优先。
  bool isRecentPrepaymentSettled(RecentPrepayment event) {
    if (event.isSettled) return true;
    if (event.amount <= 0) return false;

    final repaymentDate = LoanPlanConfig.parseLoanStartDate(
      event.repaymentDate,
    );
    if (repaymentDate == null) return false;

    final today = DateTime(
      calculationDate.year,
      calculationDate.month,
      calculationDate.day,
    );
    final scheduledDate = DateTime(
      repaymentDate.year,
      repaymentDate.month,
      repaymentDate.day,
    );
    return today.isAfter(scheduledDate);
  }

  int get calculatedRemainingTerms => _config.remainingTermsAt(calculationDate);

  String get expectedFinishMonth {
    final row = _rows.firstWhere(
      (item) => item.totalBalance < 0.01,
      orElse: () => _rows.last,
    );
    return row.month;
  }

  int get actualOverrideCount =>
      _actualPrepayments.values.where((value) => value != null).length;

  /// 计划定位与预测月份共用计算器的本地日期。
  String get currentMonth => _calculator.startMonth;

  LoanPlanRow? get _currentPlanRow {
    final month = currentMonth;
    for (final row in _rows) {
      if (row.month == month) return row;
    }
    return null;
  }

  LoanPlanRow? get _nextPlanRow {
    final nextMonth = _calculator.monthAt(1);
    for (final row in _rows) {
      if (row.month == nextMonth) return row;
    }
    return null;
  }

  /// 首行是余额校准月，当前月供展示紧随其后的银行实扣月供。
  double get currentMonthlyPayment {
    final current = _currentPlanRow;
    // 首行仅校准当前余额时，首页仍展示紧随其后的首笔银行月供。
    if (current != null &&
        !current.isArchived &&
        identical(current, _rows.first)) {
      return _nextPlanRow?.totalPayment ?? current.totalPayment;
    }
    return current?.totalPayment ?? 0;
  }

  /// 首页顶部现金流摘要显示次月月供。
  double get nextMonthlyPayment => _nextPlanRow?.totalPayment ?? 0;

  /// 首页顶部可提前还贷额按次月月供估算。
  double get nextMonthAvailablePrepayment {
    final next = _nextPlanRow;
    if (next != null) return next.availableFunds;
    return _config.monthlySalary -
        nextMonthlyPayment -
        _config.monthlyLivingCost +
        _config.monthlyExtraIncome -
        _config.monthlyOtherExpense;
  }

  /// Uses the same normal-payment row as [currentMonthlyPayment].
  double get currentAvailablePrepayment {
    final current = _currentPlanRow;
    if (current?.isArchived == true) {
      return _config.monthlySalary -
          current!.totalPayment -
          _config.monthlyLivingCost +
          _config.monthlyExtraIncome -
          _config.monthlyOtherExpense;
    }
    if (current != null && !identical(current, _rows.first)) {
      return current.availableFunds;
    }
    if (_nextPlanRow != null) return _nextPlanRow!.availableFunds;
    return _config.monthlySalary -
        currentMonthlyPayment -
        _config.monthlyLivingCost +
        _config.monthlyExtraIncome -
        _config.monthlyOtherExpense;
  }

  /// 当前余额仅扣除已实际录入或日期已到的提前还款，不预扣本月未来预约。
  double get currentCommercialBalance => _currentBalances().$1;

  /// 当前余额仅扣除已实际录入或日期已到的提前还款，不预扣本月未来预约。
  double get currentProvidentBalance => _currentBalances().$2;

  (double, double) _currentBalances() {
    final currentRow = _currentPlanRow;
    if (currentRow == null) {
      // A prior month may have fully settled both loans. Keep its history row,
      // but never restore the editable opening principal as a current balance.
      if (_rows.isNotEmpty && _rows.last.totalBalance < 0.01) {
        return (0, 0);
      }
      return (
        _config.commercialOpeningBalance,
        _config.providentOpeningBalance,
      );
    }
    if (currentRow.isArchived) {
      // 计划行保留整月交易，首页只读取截至今天最后一笔实扣后的两类余额。
      final due = currentRow.prepaymentDetails
          .where(
            (detail) =>
                !DateTime.parse(detail.repaymentDate!).isAfter(calculationDate),
          )
          .lastOrNull;
      return (
        due?.commercialClosing ??
            currentRow.commercialOpening - currentRow.commercialPrincipal,
        due?.providentClosing ??
            currentRow.providentOpening - currentRow.providentPrincipal,
      );
    }
    var commercial =
        currentRow.commercialOpening - currentRow.commercialPrincipal;
    var provident = currentRow.providentOpening - currentRow.providentPrincipal;
    // 校准首月可能只有第一笔多次提前还款明细含有正常月供。
    var normalPaymentApplied =
        currentRow.commercialPrincipal > 0 || currentRow.providentPrincipal > 0;

    final today = _calculator.calculationDate;
    for (final detail in currentRow.prepaymentDetails) {
      // 自动预测的默认日期只用于测算，当天过去也不能扣减实际余额。
      if (!detail.isRecorded) continue;
      final date = LoanPlanConfig.parseLoanStartDate(
        detail.repaymentDate ?? '',
      );
      // 仅旧版按月实还可能缺少日期；有日期的交易在还款日计入当前余额。
      final undatedRecord = date == null;
      final isDue = date != null && !date.isAfter(today);
      if (!undatedRecord && !isDue) continue;

      // The first detail applies the month's normal payment before its own
      // prepayment. Later payment values are display-only previews.
      if (!normalPaymentApplied && detail.hasNormalPaymentBefore) {
        normalPaymentApplied = true;
        commercial = math
            .max(0.0, commercial - detail.commercialPrincipalBefore)
            .toDouble();
        provident = math
            .max(0.0, provident - detail.providentPrincipalBefore)
            .toDouble();
      }

      final commercialPart = detail.amount.clamp(0.0, commercial).toDouble();
      commercial -= commercialPart;
      provident -= (detail.amount - commercialPart).clamp(0.0, provident);
    }
    return (commercial, provident);
  }

  List<String> get fixedPrepaymentMonths =>
      List.unmodifiable(List<String>.generate(3, _calculator.monthAt));

  /// Historical settled records are used to fill an empty recent-event slot.
  List<RecentPrepayment> get settledPrepaymentCandidates {
    final candidates = <RecentPrepayment>[
      for (final event in _config.recentPrepayments)
        if (isRecentPrepaymentSettled(event) &&
            event.amount > 0 &&
            LoanPlanConfig.parseLoanStartDate(event.repaymentDate) != null)
          event.copyWith(isSettled: true),
    ];
    // Old backups recorded a single actual amount for a whole month. Keep them
    // readable, but never use this fallback for event-based repayment data:
    // multiple transactions in one month must be ordered by their dates.
    final eventMonths = candidates.map((event) => event.repaymentMonth).toSet();
    final bills = {for (final bill in _paymentHistory) bill.month: bill};
    for (final row in _rows) {
      if (eventMonths.contains(row.month)) continue;
      final amount = _actualPrepayments[row.month];
      if (amount == null || amount <= 0) continue;
      // 已有历史实扣可以解释这笔月合计，删除其他行时也无需再生成替补行。
      if (bills[row.month]?.coversLegacyMonthlyAmount(amount) ?? false) {
        continue;
      }
      candidates.add(
        RecentPrepayment(
          id: RecentPrepayment.legacyMonthlyId(row.month),
          amount: amount,
          repaymentDate: row.effectivePrepaymentDate ?? '${row.month}-01',
          isSettled: true,
        ),
      );
    }
    candidates.sort(
      (left, right) => right.repaymentDate.compareTo(left.repaymentDate),
    );
    return List.unmodifiable(candidates);
  }

  RecentPrepayment? get latestSettledPrepayment {
    final candidates = settledPrepaymentCandidates;
    return candidates.isEmpty ? null : candidates.first;
  }

  /// 首页最近一笔还款取截至今天的录入记录，自动测算不计入。
  RecentPrepayment? get latestPrepaymentOnOrBeforeToday {
    final today = DateTime(
      calculationDate.year,
      calculationDate.month,
      calculationDate.day,
    );
    RecentPrepayment? latest;
    DateTime? latestDate;
    for (final row in _rows) {
      for (final detail in row.prepaymentDetails) {
        if (!detail.isRecorded) continue;
        final date = LoanPlanConfig.parseLoanStartDate(
          detail.repaymentDate ?? '',
        );
        if (date == null || date.isAfter(today)) continue;
        if (latestDate != null && !date.isAfter(latestDate)) continue;
        latestDate = date;
        latest = RecentPrepayment(
          id: detail.eventId ?? '${row.month}-${detail.repaymentDate}',
          amount: detail.amount,
          repaymentDate: detail.repaymentDate!,
          isSettled: detail.isRecorded,
        );
      }
    }
    return latest;
  }

  /// Numeric values shown on the home page, plus its expandable parameters.
  List<CalculatorReference> get calculatorReferences {
    final opening = initialBalance;
    return List.unmodifiable([
      CalculatorReference(
        label: '本月收入',
        value: _config.monthlySalary,
        isHomeSummary: true,
      ),
      CalculatorReference(
        label: '额外收入',
        value: _config.monthlyExtraIncome,
        isHomeSummary: true,
      ),
      CalculatorReference(
        label: '当月月供',
        value: currentMonthlyPayment,
        isHomeSummary: true,
      ),
      CalculatorReference(
        label: '每月生活费',
        value: _config.monthlyLivingCost,
        isHomeSummary: true,
      ),
      if (_config.monthlyOtherExpense != 0)
        CalculatorReference(
          label: '其他消费',
          value: _config.monthlyOtherExpense,
          isHomeSummary: true,
        ),
      CalculatorReference(
        label: '可供提前还贷额',
        value: currentAvailablePrepayment,
        isHomeSummary: true,
      ),
      CalculatorReference(
        label: '当前贷款余额',
        value: currentCommercialBalance + currentProvidentBalance,
        isHomeSummary: true,
      ),
      CalculatorReference(label: '当前商贷余额', value: currentCommercialBalance),
      CalculatorReference(label: '当前公积金余额', value: currentProvidentBalance),
      CalculatorReference(label: '初期商贷本金', value: opening.commercial),
      CalculatorReference(label: '初期公积金本金', value: opening.provident),
      CalculatorReference(
        label: '当前商贷年利率',
        value: _config.commercialAnnualRate * 100,
      ),
      CalculatorReference(
        label: '当前公积金年利率',
        value: _config.providentAnnualRate * 100,
      ),
      CalculatorReference(
        label: '剩余期数',
        value: calculatedRemainingTerms.toDouble(),
      ),
      ..._temporaryCalculatorReferences,
      ..._planRowCalculatorReferences(),
    ]);
  }

  Map<String, double> get calculatorReferenceValues => Map.unmodifiable({
    for (final reference in calculatorReferences)
      reference.label: reference.value,
    // 保留旧版已保存算式的引用名称，引用列表只展示合并后的还款金额。
    for (final row in _rows)
      for (final oldLabel in const ['预期提前', '预期提前（实还回填）', '实际提前'])
        '${row.month} $oldLabel': row.usedPrepayment,
  });

  /// Matches visible labels and month aliases such as `8月` and `八月`.
  bool matchesCalculatorReference(CalculatorReference reference, String query) {
    final normalizedQuery = query.trim().toLowerCase();
    if (normalizedQuery.isEmpty) return !reference.isPlanValue;
    final searchText =
        '${reference.label} ${reference.searchKeywords.join(' ')}'
            .toLowerCase();
    if (searchText.contains(normalizedQuery)) return true;

    // Combined searches are AND queries over their recognizable date fragments.
    final fragments = RegExp(
      r'(?:20)?\d{2}年|\d{1,2}月|[一二三四五六七八九十]+月|农历',
    ).allMatches(normalizedQuery).map((match) => match.group(0)!).toSet();
    return fragments.isNotEmpty && fragments.every(searchText.contains);
  }

  List<CalculatorReference> _planRowCalculatorReferences() {
    final references = <CalculatorReference>[];
    for (final row in _rows) {
      final keywords = _monthSearchKeywords(row.month);
      void add(String column, double? value) {
        if (value == null) return;
        references.add(
          CalculatorReference(
            label: '${row.month} $column',
            value: value,
            isPlanValue: true,
            searchKeywords: keywords,
          ),
        );
      }

      add('商贷月供', row.commercialPayment);
      add('商贷减少', row.commercialReduction);
      add('公积金月供', row.providentPayment);
      add('公积金减少', row.providentReduction);
      add('月供合计', row.totalPayment);
      add('总额减少', row.totalReduction);
      add('还款金额', row.usedPrepayment);
      add('当日提前利息', row.prepaymentInterestForPlan);
      add('转息前月供', row.nextMonthBasePayment);
      add('转息差额', row.transferDifference);
      add('转息前月供减少', row.nextMonthBasePaymentReduction);
      add('商贷余额', row.commercialClosing);
      add('公积金余额', row.providentClosing);
      add('本金合计', row.totalBalance);
    }
    return references;
  }

  List<String> _monthSearchKeywords(String month) {
    final match = RegExp(r'^(\d{4})-(\d{1,2})$').firstMatch(month);
    if (match == null) return [month];
    final year = int.parse(match.group(1)!);
    final monthNumber = int.parse(match.group(2)!);
    final lunar = Solar.fromYmd(year, monthNumber, 1).getLunar();
    final lunarMonth = lunar.getMonth().abs();
    final lunarChineseMonth = _chineseMonth(lunarMonth);
    return [
      month,
      '$year年$monthNumber月',
      '${year % 100}年$monthNumber月',
      '$monthNumber月',
      _chineseMonth(monthNumber),
      '${lunar.getYear()}农历$lunarMonth月',
      '${lunar.getYear()}农历$lunarChineseMonth',
      '农历$lunarMonth月',
      '农历$lunarChineseMonth',
      '$lunarMonth月',
      lunarChineseMonth,
      '农历',
    ];
  }

  String _chineseMonth(int month) => const [
    '',
    '一月',
    '二月',
    '三月',
    '四月',
    '五月',
    '六月',
    '七月',
    '八月',
    '九月',
    '十月',
    '十一月',
    '十二月',
  ][month];

  List<CalculatorReference> get temporaryCalculatorReferences =>
      List.unmodifiable(_temporaryCalculatorReferences);

  String get calculatorExpression => _calculatorExpression;

  /// Persists the unfinished calculator expression independently of loan edits.
  void updateCalculatorExpression(String value) {
    if (_calculatorExpression == value) return;
    _calculatorExpression = value;
    _persist();
  }

  void saveTemporaryCalculatorResult(double value, {String expression = ''}) {
    _temporaryCalculatorReferences.add(
      CalculatorReference(
        label: '暂存结果 ${_nextTemporaryCalculatorReference++}',
        value: value,
        expression: expression.isEmpty ? null : expression,
      ),
    );
    _persist();
    notifyListeners();
  }

  void clearTemporaryCalculatorReferences() {
    if (_temporaryCalculatorReferences.isEmpty) return;
    _temporaryCalculatorReferences.clear();
    _persist();
    notifyListeners();
  }

  /// Loads the last editable state before the first frame is rendered.
  Future<void> loadCachedState() async {
    try {
      final cachedState = await _cacheService.load();
      if (cachedState != null) {
        _config = cachedState.config;
        _actualPrepayments
          ..clear()
          ..addAll(cachedState.actualPrepayments);
        _paymentHistory = _mergedPaymentHistory(cachedState.paymentHistory);
        _recordedInitialBalance = cachedState.recordedInitialBalance;
        _calculatorExpression = cachedState.calculatorExpression;
        _restoreTemporaryCalculatorResults(
          cachedState.temporaryCalculatorResults,
          cachedState.temporaryCalculatorExpressions,
        );
      }
    } catch (_) {
      // A missing or unavailable cache falls back to the default model.
    }
    try {
      final previous = _config;
      _config = LoanPaymentHistory.reconcileMonthlyPlaceholders(
        _config,
        _paymentHistory,
      );
      _recalculate(migrateLegacyRates: true);
      // 旧缓存只在确实移除了占位行时落盘，后续启动直接读取修正后的账本。
      if (!identical(previous, _config)) await _enqueueSave(_saveState);
    } on FormatException catch (error) {
      _historyError = error.message;
      _rows = const [];
      notifyListeners();
    }
  }

  void updateActualPrepayment(String month, double? value) {
    if (_writingImport) throw const FormatException('正在保存导入的账单，请稍后再应用修改。');
    final proposed = Map.of(_actualPrepayments);
    if (value == null) {
      proposed.remove(month);
    } else {
      proposed[month] = value;
    }
    final rows = _calculator.calculate(
      _config,
      proposed,
      history: _paymentHistory,
    );
    _actualPrepayments
      ..clear()
      ..addAll(proposed);
    _rows = List.unmodifiable(rows);
    _historyError = null;
    notifyListeners();
    _persist();
  }

  void updateConfig(
    LoanPlanConfig config, {
    LoanInitialBalance? initialBalance,
  }) {
    if (_writingImport) throw const FormatException('正在保存导入的账单，请稍后再应用修改。');
    config = LoanPaymentHistory.reconcileMonthlyPlaceholders(
      config,
      _paymentHistory,
    );
    // 只在该月的逐笔金额或日期确实更改时，用用户更正后的记录替代旧月合计。
    if (!identical(_config.recentPrepayments, config.recentPrepayments)) {
      final linked = {
        for (final bill in _paymentHistory)
          for (final debit in bill.prepayments)
            if (debit.eventId != null) debit.eventId!: debit,
      };
      for (final event in config.recentPrepayments) {
        final debit = linked[event.id];
        if (debit != null &&
            (event.repaymentDate != debit.date ||
                (event.amount * 100).round() !=
                    ((debit.commercialPrincipal + debit.providentPrincipal) *
                            100)
                        .round())) {
          throw FormatException('${debit.date} 这笔已与银行流水核对。请新增补录，或导入更正后的账单。');
        }
      }
    }
    final proposedAmounts = Map.of(_actualPrepayments);
    if (_actualPrepayments.isNotEmpty &&
        !identical(_config.recentPrepayments, config.recentPrepayments)) {
      Map<String, (String, double)> entriesFor(
        LoanPlanConfig plan,
        String month,
      ) => {
        for (final event in plan.recentPrepayments)
          if (event.repaymentMonth == month)
            event.id: (event.repaymentDate, event.amount),
      };
      proposedAmounts.removeWhere(
        (month, _) =>
            !mapEquals(entriesFor(_config, month), entriesFor(config, month)),
      );
    }
    final rows = _calculator.calculate(
      config,
      proposedAmounts,
      history: _paymentHistory,
    );
    _recordedInitialBalance = initialBalance ?? _recordedInitialBalance;
    _actualPrepayments
      ..clear()
      ..addAll(proposedAmounts);
    _config = config;
    _rows = List.unmodifiable(rows);
    _historyError = null;
    notifyListeners();
    _persist();
  }

  /// Applies a user-selected backup and persists it as the new local state.
  Future<void> restoreImportedState(LoanCachedState state) {
    // 旧版纯参数备份即时应用，保留既有同步调用契约。
    if (state.paymentHistory.isEmpty && _paymentHistory.isEmpty) {
      _config = state.config;
      _actualPrepayments
        ..clear()
        ..addAll(state.actualPrepayments);
      _calculatorExpression = state.calculatorExpression;
      _restoreTemporaryCalculatorResults(
        state.temporaryCalculatorResults,
        state.temporaryCalculatorExpressions,
      );
      _recordedInitialBalance =
          state.recordedInitialBalance ?? _recordedInitialBalance;
      _recalculate();
      return _enqueueSave(_saveState);
    }
    return _writeImport(() async {
      final frozen = <LoanPaymentHistory>[];
      final history = _mergedPaymentHistory(state.paymentHistory);
      final config = LoanPaymentHistory.reconcileMonthlyPlaceholders(
        state.config,
        history,
      );
      final rows = _calculator.calculate(
        config,
        state.actualPrepayments,
        history: history,
        frozenHistory: frozen,
        migrateLegacyRates: true,
        validateImport: true,
      );
      final opening = state.recordedInitialBalance ?? _recordedInitialBalance;
      await _cacheService.save(
        config,
        state.actualPrepayments,
        paymentHistory: frozen,
        recordedInitialBalance: opening,
        calculatorExpression: state.calculatorExpression,
        temporaryCalculatorResults: state.temporaryCalculatorResults,
        temporaryCalculatorExpressions: state.temporaryCalculatorExpressions,
      );
      _config = config;
      _actualPrepayments
        ..clear()
        ..addAll(state.actualPrepayments);
      _calculatorExpression = state.calculatorExpression;
      _restoreTemporaryCalculatorResults(
        state.temporaryCalculatorResults,
        state.temporaryCalculatorExpressions,
      );
      _recordedInitialBalance = opening;
      _paymentHistory = List.unmodifiable(frozen);
      _rows = List.unmodifiable(rows);
      _historyError = null;
      notifyListeners();
    });
  }

  /// 预览导入合并后最早账单的初期本金，供确认弹窗比较。
  LoanInitialBalance? previewHistoryOpening(List<LoanPaymentHistory> records) {
    final first = _mergedPaymentHistory(records).firstOrNull;
    return first == null ? null : LoanInitialBalance.fromRecord(first);
  }

  bool changesInitialPrincipal(LoanInitialBalance proposed) {
    final current = initialBalance;
    return (proposed.commercial - current.commercial).abs() >= 0.005 ||
        (proposed.provident - current.provident).abs() >= 0.005;
  }

  /// 保存成功后从账单余额重新推算，让订阅同一计划的页面一起更新。
  Future<void> mergePaymentHistory(
    List<LoanPaymentHistory> records, {
    LoanInitialBalance? recordedInitialBalance,
  }) {
    return _writeImport(() async {
      final merged = _mergedPaymentHistory(records);
      final config = LoanPaymentHistory.reconcileMonthlyPlaceholders(
        _config,
        merged,
      );
      final frozen = <LoanPaymentHistory>[];
      _calculator.calculate(
        config,
        _actualPrepayments,
        history: merged,
        validateImport: true,
        frozenHistory: frozen,
        priorHistory: {
          for (final record in _paymentHistory) record.month: record,
        },
      );
      await _saveState(
        config: config,
        paymentHistory: frozen,
        recordedInitialBalance: recordedInitialBalance,
      );
      _config = config;
      _paymentHistory = List.unmodifiable(frozen);
      _recordedInitialBalance =
          recordedInitialBalance ?? _recordedInitialBalance;
      _recalculate();
    });
  }

  List<LoanPaymentHistory> _mergedPaymentHistory(
    List<LoanPaymentHistory> records,
  ) {
    final byMonth = {
      for (final record in _paymentHistory) record.month: record,
      for (final record in records) record.month: record,
    };
    final ordered = byMonth.values.toList()
      ..sort((a, b) => a.month.compareTo(b.month));
    return List.unmodifiable(ordered);
  }

  /// 在首页与计划详情间共享金额脱敏状态。
  void toggleAmountsMasked() {
    _amountsMasked = !_amountsMasked;
    notifyListeners();
  }

  void _recalculate({bool migrateLegacyRates = false}) {
    final frozen = <LoanPaymentHistory>[];
    _rows = List.unmodifiable(
      _calculator.calculate(
        _config,
        _actualPrepayments,
        history: _paymentHistory,
        frozenHistory: frozen,
        migrateLegacyRates: migrateLegacyRates,
      ),
    );
    _paymentHistory = List.unmodifiable(frozen);
    _historyError = null;
    notifyListeners();
  }

  void _restoreTemporaryCalculatorResults(
    List<double> results,
    List<String?> expressions,
  ) {
    _temporaryCalculatorReferences
      ..clear()
      ..addAll(
        results.indexed.map(
          (item) => CalculatorReference(
            label: '暂存结果 ${item.$1 + 1}',
            value: item.$2,
            expression: item.$1 < expressions.length
                ? expressions[item.$1]
                : null,
          ),
        ),
      );
    _nextTemporaryCalculatorReference =
        _temporaryCalculatorReferences.length + 1;
  }

  void _persist() {
    unawaited(_enqueueSave(_saveState));
  }

  /// 导入写盘期间保持其校验时使用的贷款参数；其他导入仍按提交顺序排队。
  Future<void> _writeImport(Future<void> Function() save) =>
      _enqueueSave(() async {
        _writingImport = true;
        try {
          await save();
        } finally {
          _writingImport = false;
        }
      });

  Future<void> _enqueueSave(Future<void> Function() save) {
    // Take the snapshot when its turn arrives so plan edits and imports
    // always build on the latest history committed by the previous save.
    final result = _pendingSave.then((_) => save());
    _pendingSave = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> _saveState({
    LoanPlanConfig? config,
    List<LoanPaymentHistory>? paymentHistory,
    LoanInitialBalance? recordedInitialBalance,
  }) {
    return _cacheService.save(
      config ?? _config,
      Map<String, double?>.of(_actualPrepayments),
      paymentHistory: paymentHistory ?? _paymentHistory,
      recordedInitialBalance: recordedInitialBalance ?? _recordedInitialBalance,
      calculatorExpression: _calculatorExpression,
      temporaryCalculatorResults: _temporaryCalculatorReferences
          .map((reference) => reference.value)
          .toList(growable: false),
      temporaryCalculatorExpressions: _temporaryCalculatorReferences
          .map((reference) => reference.expression)
          .toList(growable: false),
    );
  }
}
