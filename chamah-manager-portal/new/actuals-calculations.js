const numberValue = (value) => Number(value || 0);
const monthKey = (value) => String(value || '').slice(0, 7);

const MONTHLY_BANK_FEE_UNITS = ['מחנה', 'מרכזי', 'סניף', 'אשקלון', 'נאות', 'גנון'];

// Allocate one month's fee pool without mutating source transactions. The caller
// supplies already-verified occupancy evidence; missing/unverified evidence holds
// the month instead of inventing a denominator or silently under-allocating.
export function allocateMonthlyBankFees({ feeRows = [], occupancyRows = [], month, effectiveFrom = '2026-09-01', units = MONTHLY_BANK_FEE_UNITS } = {}) {
  const targetMonth = monthKey(month);
  if (!targetMonth || `${targetMonth}-01` < effectiveFrom) return { status: 'NOT_APPLICABLE', month: targetMonth, allocations: [], sourceTransactions: [] };
  const targetUnits = [...units];
  const unitSet = new Set(targetUnits);
  const unique = new Map();
  (feeRows || []).filter((row) => monthKey(row.transaction_date || row.budget_month) === targetMonth).forEach((row) => {
    const sourceId = row.source_fingerprint || row.bank_transaction_id || row.source_record_id;
    if (!sourceId || unique.has(sourceId) || row.movement_type === 'INTERNAL' || row.movement_type === 'EXCLUDE') return;
    const amount = numberValue(row.amount ?? row.debit_amount ?? row.allocation_amount);
    if (!Number.isFinite(amount) || amount <= 0) return;
    unique.set(sourceId, { sourceId, amount, bankAccountId: row.bank_account_id || null });
  });
  const evidence = new Map();
  (occupancyRows || []).forEach((row) => {
    const unit = row.unit_name || row.display_name || row.allocation_unit_name;
    if (unitSet.has(unit) && row.verified === true && Number.isFinite(Number(row.children_count)) && Number(row.children_count) >= 0) evidence.set(unit, Number(row.children_count));
  });
  const missingUnits = targetUnits.filter((unit) => !evidence.has(unit));
  const sourceTransactions = [...unique.values()];
  const totalFees = sourceTransactions.reduce((sum, row) => sum + row.amount, 0);
  if (missingUnits.length || evidence.size === 0) return { status: 'HOLD', reason: 'MISSING_OR_UNVERIFIED_OCCUPANCY', month: targetMonth, missingUnits, totalFees, allocations: [], sourceTransactions };
  const totalChildren = targetUnits.reduce((sum, unit) => sum + evidence.get(unit), 0);
  if (totalChildren <= 0) return { status: 'HOLD', reason: 'NO_VERIFIED_OCCUPANCY', month: targetMonth, missingUnits: [], totalFees, allocations: [], sourceTransactions };
  const cents = Math.round(totalFees * 100);
  let assigned = 0;
  const allocations = targetUnits.map((unit, index) => {
    const rawCents = cents * evidence.get(unit) / totalChildren;
    const centsValue = index === targetUnits.length - 1 ? cents - assigned : Math.floor(rawCents);
    assigned += centsValue;
    return { unit_name: unit, children_count: evidence.get(unit), amount: centsValue / 100, ratio: evidence.get(unit) / totalChildren, month: targetMonth, source_transaction_ids: sourceTransactions.map((row) => row.sourceId) };
  });
  return { status: 'ALLOCATED', month: targetMonth, totalFees: cents / 100, totalChildren, allocations, sourceTransactions };
}

export const PAYROLL_CATEGORY_CODES = new Set(['CAT-PAYROLL-STAFF', 'CAT-PAYROLL-NONSTAFF']);

export function bankActualEffect(row, category) {
  if (!row?.movement_type || !row?.allocation_unit_id || !row?.budget_month || !row?.budget_category_id || !category) return 0;
  if (row.movement_type === 'INTERNAL' || row.movement_type === 'EXCLUDE') return 0;
  if (PAYROLL_CATEGORY_CODES.has(category.budget_category_code)) return 0;
  const amount = numberValue(row.allocation_amount);
  if (row.movement_type === 'INCOME' && category.category_type === 'INCOME') return amount;
  if (row.movement_type === 'EXPENSE' && category.category_type === 'EXPENSE') return -amount;
  return 0;
}

export function buildBankActuals(rows, categories, daycares = []) {
  const categoryById = categories instanceof Map ? categories : new Map((categories || []).map((item) => [item.budget_category_id, item]));
  const daycareByUnit = new Map(daycares.map((item) => [item.allocation_unit_id, item]));
  return (rows || []).map((row) => {
    const category = categoryById.get(row.budget_category_id);
    const canonicalDaycare = daycareByUnit.get(row.allocation_unit_id);
    const attributionComplete = !canonicalDaycare || row.daycare_id === canonicalDaycare.daycare_id;
    const effect = attributionComplete ? bankActualEffect(row, category) : 0;
    const kind = attributionComplete && row.movement_type === 'INCOME' && category?.category_type === 'INCOME' && !PAYROLL_CATEGORY_CODES.has(category?.budget_category_code) ? 'income'
      : attributionComplete && row.movement_type === 'EXPENSE' && category?.category_type === 'EXPENSE' && !PAYROLL_CATEGORY_CODES.has(category?.budget_category_code) ? 'expense' : 'none';
    return { ...row, category, effect, kind };
  });
}

function canonicalPayrollAttribution(record, daycareByUnit) {
  const unitId = record.actual_allocation_unit_id;
  if (!unitId) return null;
  const daycare = daycareByUnit.get(unitId);
  if (!daycare) return record.actual_daycare_id ? null : { allocationUnitId: unitId, daycareId: null };
  return record.actual_daycare_id === daycare.daycare_id ? { allocationUnitId: unitId, daycareId: daycare.daycare_id } : null;
}

export function buildPayrollActuals({ records = [], daycares = [], roles = [], categories = [], selectedMonths, selectedUnitIds } = {}) {
  const daycareByUnit = new Map(daycares.map((item) => [item.allocation_unit_id, item]));
  const roleById = new Map(roles.map((item) => [item.role_id, item]));
  const categoryByCode = new Map(categories.map((item) => [item.budget_category_code, item]));
  const childrenByParent = new Map();
  records.filter((row) => row.row_kind === 'SPLIT' && row.parent_payroll_record_id).forEach((row) => {
    if (!childrenByParent.has(row.parent_payroll_record_id)) childrenByParent.set(row.parent_payroll_record_id, []);
    childrenByParent.get(row.parent_payroll_record_id).push(row);
  });
  const rows = [];
  const issues = [];
  records.filter((row) => row.row_kind !== 'SPLIT').forEach((parent) => {
    if (selectedMonths && !selectedMonths.has(monthKey(parent.payroll_month))) return;
    const children = childrenByParent.get(parent.payroll_record_id) || [];
    const sources = children.length ? children : [parent];
    if (children.length) {
      const childTotal = children.reduce((total, child) => total + numberValue(child.employer_cost), 0);
      if (Math.abs(childTotal - numberValue(parent.employer_cost)) > .01) issues.push({ code: 'PAYROLL_SPLIT_MISMATCH', payrollRecordId: parent.payroll_record_id, month: monthKey(parent.payroll_month), expected: numberValue(parent.employer_cost), actual: childTotal });
    }
    sources.forEach((source) => {
      const attribution = canonicalPayrollAttribution(source, daycareByUnit);
      if (!attribution) {
        issues.push({ code: 'PAYROLL_ATTRIBUTION_INSUFFICIENT', payrollRecordId: parent.payroll_record_id, sourceRecordId: source.payroll_record_id, month: monthKey(parent.payroll_month) });
        return;
      }
      if (selectedUnitIds && !selectedUnitIds.has(attribution.allocationUnitId)) return;
      const role = roleById.get(source.role_id);
      const categoryCode = role?.role_code === 'ROLE-CAREGIVER' ? 'CAT-PAYROLL-STAFF' : 'CAT-PAYROLL-NONSTAFF';
      rows.push({ ...source, payroll_month: parent.payroll_month, parent_payroll_record_id: parent.payroll_record_id, allocation_unit_id: attribution.allocationUnitId, daycare_id: attribution.daycareId, budget_category_id: categoryByCode.get(categoryCode)?.budget_category_id || null, actual_amount: numberValue(source.employer_cost), actual_hours: source.actual_hours == null ? null : numberValue(source.actual_hours), role });
    });
  });
  return { rows, issues };
}

export function summarizeActuals({ bankRows = [], payrollRows = [] } = {}) {
  const incomeRows = bankRows.filter((row) => row.kind === 'income');
  const expenseRows = bankRows.filter((row) => row.kind === 'expense');
  return {
    incomeRows,
    expenseRows,
    income: incomeRows.length ? incomeRows.reduce((total, row) => total + row.effect, 0) : null,
    expenses: expenseRows.length ? expenseRows.reduce((total, row) => total + row.effect, 0) : null,
    payroll: payrollRows.length ? payrollRows.reduce((total, row) => total + row.actual_amount, 0) : null,
    actualHours: payrollRows.some((row) => row.actual_hours != null) ? payrollRows.reduce((total, row) => total + numberValue(row.actual_hours), 0) : null,
  };
}

export function categoryActuals({ bankRows = [], payrollRows = [] } = {}) {
  const values = new Map();
  const add = (categoryId, daycareId, amount) => {
    if (!categoryId || !daycareId) return;
    const key = `${categoryId}|${daycareId}`;
    values.set(key, (values.get(key) || 0) + numberValue(amount));
  };
  bankRows.filter((row) => row.kind !== 'none').forEach((row) => add(row.budget_category_id, row.daycare_id, row.effect));
  payrollRows.forEach((row) => add(row.budget_category_id, row.daycare_id, row.actual_amount));
  return values;
}

// Canonical multi-source actuals. A stable source identity may contribute at
// most one canonical economic event. Analytical allocations (Rule 42) are
// report-only and are intentionally excluded from organization totals.
export function resolveBudgetActuals({ sources = [], employeeAllocations = [], departmentPolicies = [], reportingRules = [] } = {}) {
  const issues = [];
  const canonical = [];
  const seen = new Set();
  const activeEmployeeRules = (employeeAllocations || []).filter((rule) => rule.lifecycle_status !== 'ARCHIVED');
  const activeDepartmentPolicies = (departmentPolicies || []).filter((rule) => rule.lifecycle_status !== 'ARCHIVED');

  const add = (row) => {
    const month = monthKey(row.reporting_month || row.month);
    const economicEventType = row.economic_event_type || 'ACTUAL_EXPENSE';
    const identity = `${row.source_type_code}|${row.source_record_id}|${row.source_version || '1'}|${economicEventType}`;
    if (!month || !row.source_type_code || !row.source_record_id) {
      issues.push({ code: 'ACTUAL_ATTRIBUTION_INCOMPLETE', identity, row });
      return;
    }
    const policies = !row.budget_category_id && row.allocation_unit_id ? activeDepartmentPolicies.filter((rule) => rule.allocation_unit_id === row.allocation_unit_id && (!rule.source_type_code || rule.source_type_code === row.source_type_code) && inMonthRange(month, rule.effective_from, rule.effective_to)) : [];
    const specific = policies.filter((rule) => rule.source_type_code === row.source_type_code);
    const applicable = specific.length ? specific : policies.filter((rule) => !rule.source_type_code);
    const classificationStatus = row.classification_status || (row.allocation_unit_id && row.budget_category_id ? 'RESOLVED' : applicable.length > 1 ? 'AMBIGUOUS' : applicable[0]?.expense_treatment === 'INTENTIONALLY_NON_BUDGETED' ? 'INTENTIONALLY_NON_BUDGETED' : 'UNRESOLVED');
    if (classificationStatus === 'AMBIGUOUS' || classificationStatus === 'UNRESOLVED') issues.push({ code: `ACTUAL_${classificationStatus}`, identity, row });
    if (seen.has(identity)) {
      issues.push({ code: 'DUPLICATE_ACTUAL_SOURCE', identity });
      return;
    }
    seen.add(identity);
    canonical.push({ ...row, reporting_month: month, economic_event_type: economicEventType, amount: moneyValue(row.amount), analytical_only: false, classification_status: classificationStatus, department_expense_policy_id: applicable.length === 1 ? applicable[0].department_expense_policy_id || null : null });
  };

  (sources || []).forEach((source) => {
    if (source.source_type_code !== 'PAYROLL' || source.allocation_unit_id) return add(source);
    const month = monthKey(source.reporting_month || source.month);
    const rules = activeEmployeeRules.filter((rule) => rule.employee_id === source.employee_id && inMonthRange(month, rule.effective_from, rule.effective_to));
    const percent = rules.reduce((sum, rule) => sum + numberValue(rule.allocation_percent), 0);
    if (!rules.length) {
      return add({ ...source, allocation_unit_id: source.default_allocation_unit_id || null, daycare_id: source.default_daycare_id || null, budget_category_id: source.default_budget_category_id || null, attribution_status: source.default_allocation_unit_id && source.default_budget_category_id ? 'DEFAULT_EXISTING_ATTRIBUTION' : 'UNCLASSIFIED_DEFAULT_ATTRIBUTION' });
    }
    rules.forEach((rule) => add({ ...source, source_record_id: `${source.source_record_id}:${rule.employee_budget_allocation_id || rule.budget_category_id}`, allocation_unit_id: rule.allocation_unit_id, daycare_id: rule.daycare_id || null, budget_category_id: rule.budget_category_id, amount: moneyValue(numberValue(source.amount) * numberValue(rule.allocation_percent) / 100) }));
    if (percent < 100) {
      issues.push({ code: 'PAYROLL_ALLOCATION_INCOMPLETE', source_record_id: source.source_record_id, reporting_month: month, allocation_percent: percent });
      add({ ...source, source_record_id: `${source.source_record_id}:RECURRING-RESIDUAL`, allocation_unit_id: source.default_allocation_unit_id || null, daycare_id: source.default_daycare_id || null, budget_category_id: null, amount: moneyValue(numberValue(source.amount) * (100 - percent) / 100), attribution_status: 'UNCLASSIFIED_PARTIAL_RECURRING' });
    }
  });

  const analytical = [];
  canonical.filter((row) => row.economic_event_type === 'ACTUAL_EXPENSE').forEach((row) => {
    reportingRules.filter((rule) => rule.lifecycle_status !== 'ARCHIVED' && rule.owner_allocation_unit_id === row.allocation_unit_id && (!rule.source_type_code || rule.source_type_code === row.source_type_code) && (!rule.budget_category_id || rule.budget_category_id === row.budget_category_id) && inMonthRange(row.reporting_month, rule.effective_from, rule.effective_to)).forEach((rule) => {
      analytical.push({ ...row, source_record_id: `${row.source_record_id}:RULE42:${rule.budget_expense_reporting_rule_id || rule.target_allocation_unit_id}`, allocation_unit_id: rule.target_allocation_unit_id, daycare_id: rule.target_daycare_id || null, amount: moneyValue(row.amount * numberValue(rule.allocation_percent) / 100), analytical_only: true, reporting_rule_number: 42 });
    });
  });

  return {
    canonicalRows: canonical,
    analyticalRows: analytical,
    issues,
    actualExpenseTotal: moneyValue(canonical.filter((row) => row.economic_event_type === 'ACTUAL_EXPENSE').reduce((sum, row) => sum + row.amount, 0)),
    paymentTotal: moneyValue(canonical.filter((row) => row.economic_event_type === 'PAYMENT').reduce((sum, row) => sum + row.amount, 0)),
    resolvedActualExpenseTotal: moneyValue(canonical.filter((row) => row.economic_event_type === 'ACTUAL_EXPENSE' && row.classification_status === 'RESOLVED').reduce((sum, row) => sum + row.amount, 0)),
    intentionallyNonBudgetedActualExpenseTotal: moneyValue(canonical.filter((row) => row.economic_event_type === 'ACTUAL_EXPENSE' && row.classification_status === 'INTENTIONALLY_NON_BUDGETED').reduce((sum, row) => sum + row.amount, 0)),
    ambiguousActualExpenseTotal: moneyValue(canonical.filter((row) => row.economic_event_type === 'ACTUAL_EXPENSE' && row.classification_status === 'AMBIGUOUS').reduce((sum, row) => sum + row.amount, 0)),
    unresolvedActualExpenseTotal: moneyValue(canonical.filter((row) => row.economic_event_type === 'ACTUAL_EXPENSE' && row.classification_status === 'UNRESOLVED').reduce((sum, row) => sum + row.amount, 0)),
  };
}

const moneyValue = (value) => Math.round((numberValue(value) + Number.EPSILON) * 100) / 100;
const inMonthRange = (month, from, to) => (!from || month >= monthKey(from)) && (!to || month <= monthKey(to));
