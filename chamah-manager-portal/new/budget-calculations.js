const numberValue = (value) => Number(value || 0);
const monthKey = (value) => String(value || '').slice(0, 7);
const moneyRound = (value) => Math.round((value + Number.EPSILON) * 100) / 100;
const GOVERNED_RULE_KEYS = Object.freeze({
  schoolYear: 'f241eb2f-312a-43f9-b4a3-ec700401784a', staffingYear: '0e5f4efd-3098-48b4-a12c-63ad8c644345',
  ratio: 'e3f98483-6328-4cba-8529-5b16db7addb4', rounding: '0d1da6d4-fd05-4238-becc-099ff44ce98e',
  aggregation: 'e0b15e9f-1b01-4ab7-918c-bcd16348aefa', hours: '1f1d1171-c33f-48be-9a60-2b400e5cf66e',
  context: '741d22b8-a5f9-4fb7-a991-665ed8b01356',
  monthlyRealisticStaffing: 'b8a3d3cd-c8d9-4a56-8e15-4ed086843cef',
  annualStaffingBaseline: 'ffa80b01-9ea0-45d9-a5f0-43bb3bf58785',
});
const ANNUAL_STAFFING_CATEGORY_CODES = new Set(['CAT-TRAINING', 'CAT-ANNUAL-TRIP', 'CAT-HOLIDAY-GIFT-CARD', 'CAT-TEAM-BONDING']);

export function roundNearestHalf(value) {
  return Math.floor(numberValue(value) * 2 + 0.5 + Number.EPSILON) / 2;
}

function inDateRange(month, from, to) {
  const key = monthKey(month);
  return (!from || key >= monthKey(from)) && (!to || key <= monthKey(to));
}

function inMonthIdRange(monthId, fromId, toId, monthOrder) {
  const value = monthOrder.get(monthId);
  const from = monthOrder.get(fromId);
  const to = monthOrder.get(toId);
  return value != null && (from == null || value >= from) && (to == null || value <= to);
}

// BR-0015: round each age-group staffing requirement upward to the next half position.
export function roundRequiredStaff(value) {
  return Math.ceil(numberValue(value) * 2 - Number.EPSILON) / 2;
}

// Occupancy calculator contract: sum mixed-age fractions before rounding to a whole caregiver.
// Financial Dashboard keeps using roundRequiredStaff above.
export function roundOccupancyCaregivers(value) {
  return Math.ceil(numberValue(value) - Number.EPSILON);
}

export function calculateBudgetModel(data, options) {
  const selectedMonths = [...options.months].sort();
  const selectedUnitIds = new Set(options.unitIds || []);
  const includeAllUnits = !selectedUnitIds.size;
  const issues = [];
  const rows = [];
  const monthRows = data.months.filter((item) => item.school_year_id === options.schoolYearId);
  const monthByKey = new Map(monthRows.map((item) => [monthKey(item.start_date), item]));
  const monthOrder = new Map(monthRows.map((item) => [item.school_year_month_id, item.school_year_sequence]));
  const ageById = new Map(data.ageGroups.map((item) => [item.age_group_id, item]));
  const categoryById = new Map(data.budgetCategories.map((item) => [item.budget_category_id, item]));
  const categoryByCode = new Map(data.budgetCategories.map((item) => [item.budget_category_code, item]));
  const dsyById = new Map(data.dsy.map((item) => [item.daycare_school_year_id, item]));
  const classroomsById = new Map(data.classrooms.map((item) => [item.classroom_id, item]));
  const relevantDaycares = data.daycares.filter((item) => item.lifecycle_status === 'ACTIVE' && (includeAllUnits || selectedUnitIds.has(item.allocation_unit_id)));
  const governedRules = data.calculationRules || [];
  const governedRule = (ruleKey, key) => governedRules.find((rule) => rule.rule_key === ruleKey && rule.enforcement_status === 'ENFORCED' && inDateRange(key, rule.effective_from, rule.effective_to));

  const addIssue = (code, message, context = {}) => issues.push({ code, message, ...context });
  const ruleActive = (rule, key) => rule.lifecycle_status === 'ACTIVE' && inDateRange(key, rule.effective_from, rule.effective_to);

  for (const key of selectedMonths) {
    const monthRow = monthByKey.get(key);
    if (!monthRow) { addIssue('MISSING_MONTH', 'חודש הדיווח אינו מוגדר בשנת הלימודים.', { month: key }); continue; }
    const calendar = data.workCalendars.find((item) => item.school_year_month_id === monthRow.school_year_month_id);
    const legacyWorkdays = calendar ? numberValue(calendar.sun_thu_workdays) + numberValue(calendar.friday_workdays) : null;
    const legacyOperatingHours = calendar ? numberValue(calendar.sun_thu_hours_per_day) * numberValue(calendar.sun_thu_workdays) + numberValue(calendar.friday_hours_per_day) * numberValue(calendar.friday_workdays) : null;
    if (!calendar) addIssue('MISSING_WORK_CALENDAR', 'חסרים ימי עבודה ושעות פעילות לחודש.', { month: key });
    const staffingParameter = data.staffingParameters.find((item) => item.school_year_id === options.schoolYearId && item.lifecycle_status === 'ACTIVE' && inMonthIdRange(monthRow.school_year_month_id, item.effective_from_month_id, item.effective_to_month_id, monthOrder));
    if (!staffingParameter?.hourly_budget_cost) addIssue('MISSING_HOURLY_BUDGET_COST', 'עלות שעת תקציב לצוות לא יובאה מ-Google Sheets v2.', { month: key });

    for (const daycare of relevantDaycares) {
      const operatingResult = (data.daycareOperatingResults || []).find((item) => item.daycare_id === daycare.daycare_id && item.school_year_month_id === monthRow.school_year_month_id && item.calculation_status === 'CALCULATED');
      const workdays = operatingResult ? numberValue(operatingResult.operating_days) : legacyWorkdays;
      const operatingHours = operatingResult ? (numberValue(operatingResult.regular_minutes) + numberValue(operatingResult.short_day_minutes)) / 60 : legacyOperatingHours;
      const dsy = data.dsy.find((item) => item.daycare_id === daycare.daycare_id && item.school_year_id === options.schoolYearId && item.is_operating);
      if (!dsy) { addIssue('MISSING_DAYCARE_YEAR', 'חסרה הגדרת מעון לשנת הלימודים.', { month: key, daycare: daycare.display_name }); continue; }
      const activeClassrooms = data.classrooms.filter((item) => item.daycare_school_year_id === dsy.daycare_school_year_id && item.lifecycle_status === 'ACTIVE' && inDateRange(key, item.effective_from, item.effective_to));
      const daycareEnrollment = data.enrollment.filter((item) => monthKey(item.reporting_month) === key && activeClassrooms.some((room) => room.classroom_id === item.classroom_id));
      const classroomRows = [];
      let children = 0;
      let requiredStaff = 0;
      let requiredHours = 0;
      let tuitionBudget = 0;
      const ratioInstruction = governedRule(GOVERNED_RULE_KEYS.ratio, key);
      const roundingInstruction = governedRule(GOVERNED_RULE_KEYS.rounding, key);
      const hoursInstruction = governedRule(GOVERNED_RULE_KEYS.hours, key);
      const aggregationInstruction = governedRule(GOVERNED_RULE_KEYS.aggregation, key);
      const contextInstructions = [GOVERNED_RULE_KEYS.schoolYear, GOVERNED_RULE_KEYS.staffingYear, GOVERNED_RULE_KEYS.context].map((ruleKey) => governedRule(ruleKey, key)).filter(Boolean);

      for (const classroom of activeClassrooms) {
        const enrollmentRows = daycareEnrollment.filter((item) => item.classroom_id === classroom.classroom_id);
        let classroomStaff = 0;
        let classroomTuition = 0;
        for (const enrollment of enrollmentRows) {
          const age = ageById.get(enrollment.age_group_id);
          if (!age) { addIssue('MISSING_AGE_GROUP', 'לרשומת הילדים חסרה קבוצת גיל.', { month: key, daycare: daycare.display_name, classroom: classroom.display_name }); continue; }
          const childCount = numberValue(enrollment.children_count);
          children += childCount;
          const staffingRule = data.budgetRules.find((rule) => rule.budget_category_id === categoryByCode.get('CAT-PAYROLL-STAFF')?.budget_category_id && rule.school_year_id === options.schoolYearId && rule.standard_type === dsy.staffing_standard_type && rule.age_group_id === enrollment.age_group_id && ruleActive(rule, key));
          if (!staffingRule?.parameter_1) addIssue('MISSING_STAFFING_RULE', 'חסר כלל תקינה לקבוצת הגיל ולסוג התקינה.', { month: key, daycare: daycare.display_name, classroom: classroom.display_name, ageGroup: age.display_name });
          const governedRatio = ratioInstruction?.definition?.[String(dsy.staffing_standard_type || '').toLowerCase()]?.[String(age.age_group_code || '').toLowerCase()];
          if (ratioInstruction && !governedRatio) addIssue('GOVERNED_RATIO_MISSING', 'כלל התקינה המאושר אינו מכסה את סוג התקינה וקבוצת הגיל.', { month: key, daycare: daycare.display_name, classroom: classroom.display_name, ageGroup: age.display_name, calculationRuleId: ratioInstruction.calculation_rule_id });
          const ratio = ratioInstruction ? numberValue(governedRatio) : numberValue(staffingRule?.parameter_1);
          const roundingStep = roundingInstruction ? numberValue(roundingInstruction.definition?.rounding_step) : 0.5;
          const ageStaff = ratio > 0 && roundingStep > 0 ? Math.max(numberValue(staffingRule?.minimum_staff), Math.ceil((childCount / ratio) / roundingStep - Number.EPSILON) * roundingStep) : 0;
          classroomStaff += ageStaff;

          const tuitionRules = data.budgetRules.filter((rule) => rule.budget_category_id === categoryByCode.get('CAT-TUITION')?.budget_category_id && rule.school_year_id === options.schoolYearId && ruleActive(rule, key));
          const tuitionRule = tuitionRules.find((rule) => rule.daycare_id === daycare.daycare_id) || tuitionRules.find((rule) => !rule.daycare_id && rule.standard_type === dsy.tuition_standard_type && rule.age_group_id === enrollment.age_group_id);
          if (!tuitionRule?.numeric_value) addIssue('MISSING_TUITION_RULE', 'חסר כלל שכר לימוד לקבוצת הגיל ולסוג המעון.', { month: key, daycare: daycare.display_name, classroom: classroom.display_name, ageGroup: age.display_name });
          classroomTuition += childCount * numberValue(tuitionRule?.numeric_value);
          classroomRows.push({ type: 'classroom', month: key, allocationUnitId: daycare.allocation_unit_id, daycareId: daycare.daycare_id, daycare: daycare.display_name, classroomId: classroom.classroom_id, classroom: classroom.display_name, ageGroup: age.display_name, children: childCount, requiredCaregivers: ageStaff, operatingHours, requiredHours: operatingHours == null ? null : ageStaff * operatingHours, tuitionBudget: childCount * numberValue(tuitionRule?.numeric_value), calculationTrace: ratioInstruction && roundingInstruction ? { ratioRule: { calculationRuleId: ratioInstruction.calculation_rule_id, ruleKey: ratioInstruction.rule_key, version: ratioInstruction.version, approvalId: ratioInstruction.approval_id }, roundingRule: { calculationRuleId: roundingInstruction.calculation_rule_id, ruleKey: roundingInstruction.rule_key, version: roundingInstruction.version, approvalId: roundingInstruction.approval_id }, aggregationRule: aggregationInstruction ? { calculationRuleId: aggregationInstruction.calculation_rule_id, ruleKey: aggregationInstruction.rule_key, version: aggregationInstruction.version, approvalId: aggregationInstruction.approval_id } : null, hoursRule: hoursInstruction ? { calculationRuleId: hoursInstruction.calculation_rule_id, ruleKey: hoursInstruction.rule_key, version: hoursInstruction.version, approvalId: hoursInstruction.approval_id } : null, contextRules: contextInstructions.map((rule) => ({ calculationRuleId: rule.calculation_rule_id, ruleKey: rule.rule_key, version: rule.version, approvalId: rule.approval_id })), source: { enrollmentId: enrollment.monthly_enrollment_id, classroomId: classroom.classroom_id, operatingResult: operatingResult ? { daycareId: operatingResult.daycare_id, schoolYearMonthId: operatingResult.school_year_month_id } : null } } : null });
        }
        requiredStaff += classroomStaff;
        requiredHours += operatingHours == null ? 0 : classroomStaff * operatingHours;
        tuitionBudget += classroomTuition;
      }

      const caregiverBudget = staffingParameter?.hourly_budget_cost && calendar ? requiredHours * numberValue(staffingParameter.hourly_budget_cost) : null;
      const fixedSourceRules = data.budgetRules.filter((rule) => rule.budget_category_id === categoryByCode.get('CAT-PAYROLL-NONSTAFF')?.budget_category_id && rule.daycare_id === daycare.daycare_id && rule.school_year_id === options.schoolYearId);
      const fixedRules = fixedSourceRules.filter((rule) => ruleActive(rule, key));
      const fixedRows = fixedRules.map((rule) => ({ type: 'fixed', month: key, allocationUnitId: daycare.allocation_unit_id, daycareId: daycare.daycare_id, daycare: daycare.display_name, role: rule.parameter_1 || 'תפקיד קבוע', positions: numberValue(rule.parameter_2), monthlyCostPerPosition: numberValue(rule.numeric_value), budget: numberValue(rule.parameter_2) * numberValue(rule.numeric_value), category: categoryById.get(rule.budget_category_id)?.display_name || '' }));
      const fixedBudget = fixedRows.reduce((total, row) => total + row.budget, 0);
      if (!fixedSourceRules.length) addIssue('MISSING_FIXED_STAFF_RULE', 'לא נמצאו כללי עובדים קבועים למעון.', { month: key, daycare: daycare.display_name });
      const monthlyStaffingRule = governedRule(GOVERNED_RULE_KEYS.monthlyRealisticStaffing, key);
      const annualBaselineRule = governedRule(GOVERNED_RULE_KEYS.annualStaffingBaseline, key);
      const activeManagerPositions = fixedRows.filter((row) => /מנהל|manager/i.test(row.role)).reduce((sum, row) => sum + row.positions, 0);
      const activeCookPositions = fixedRows.filter((row) => /טבח|מבשל|cook/i.test(row.role)).reduce((sum, row) => sum + row.positions, 0);
      const holidayHours = numberValue(operatingResult?.holiday_hours);
      const calculatedMonthlyStaffFte = roundNearestHalf((requiredStaff * (numberValue(operatingHours) + holidayHours)) / 160 + activeManagerPositions + activeCookPositions);
      const persistedMonthly = (data.monthlyStaffingResults || []).find((item) => item.daycare_id === daycare.daycare_id && item.school_year_month_id === monthRow.school_year_month_id && item.lifecycle_status === 'ACTIVE');
      const annualBaseline = (data.annualStaffingBaselines || []).find((item) => item.daycare_id === daycare.daycare_id && item.school_year_id === options.schoolYearId && item.lifecycle_status === 'ACTIVE' && inDateRange(key, item.effective_from, item.effective_to));
      const monthlyRealisticStaffFte = daycare.daycare_code === 'DC-GANON' && annualBaseline ? numberValue(annualBaseline.approved_staff_fte) : calculatedMonthlyStaffFte;
      if (monthlyStaffingRule && !persistedMonthly) addIssue('MISSING_MONTHLY_STAFFING_RESULT', 'חסר חישוב תקינה חודשי מאושר ושמור.', { month: key, daycare: daycare.display_name });
      if (monthlyStaffingRule && persistedMonthly && numberValue(persistedMonthly.informational_staff_fte) !== monthlyRealisticStaffFte) addIssue('STALE_MONTHLY_STAFFING_RESULT', 'חישוב התקינה החודשי השמור אינו תואם לקלט הקנוני.', { month: key, daycare: daycare.display_name });
      if (annualBaselineRule && !annualBaseline) addIssue('MISSING_ANNUAL_STAFFING_BASELINE', 'חסר בסיס תקינה שנתי מאושר למעון.', { month: key, daycare: daycare.display_name });
      const budgetStaffFte = annualBaselineRule ? numberValue(annualBaseline?.approved_staff_fte) : (staffingParameter?.monthly_hours_per_fte ? requiredHours / numberValue(staffingParameter.monthly_hours_per_fte) : 0);
      const expenseRows = [];
      const expenseRules = data.budgetRules.filter((rule) => categoryById.get(rule.budget_category_id)?.category_type === 'EXPENSE' && !['CAT-PAYROLL-STAFF', 'CAT-PAYROLL-NONSTAFF'].includes(categoryById.get(rule.budget_category_id)?.budget_category_code) && rule.school_year_id === options.schoolYearId && ruleActive(rule, key) && rule.show_budget !== false && (rule.display_scope === 'ALL_DAYCARES' || rule.display_scope === 'SPECIFIC_DAYCARE' && rule.daycare_id === daycare.daycare_id));
      const byCategory = new Map();
      for (const rule of expenseRules) {
        const code = categoryById.get(rule.budget_category_id)?.budget_category_code;
        const current = byCategory.get(code);
        if (!current || rule.daycare_id === daycare.daycare_id) byCategory.set(code, rule);
      }
      for (const rule of byCategory.values()) {
        const rate = numberValue(rule.parameter_1);
        const method = rule.calculation_method;
        let budget = null;
        if (method === 'PER_CHILD') budget = children * rate;
        else if (method === 'PER_CHILD_WORKDAY' && workdays != null) budget = children * workdays * rate;
        else if (method === 'PER_CHILD_ANNUAL') budget = children * rate / 12;
        else if (method === 'PER_CLASSROOM_ANNUAL') budget = activeClassrooms.length * rate / 12;
        else if (method === 'PER_STAFF_ANNUAL' && ANNUAL_STAFFING_CATEGORY_CODES.has(code)) budget = annualBaseline ? budgetStaffFte * rate / 12 : null;
        else if (method === 'PER_STAFF_ANNUAL') addIssue('UNSUPPORTED_STAFFING_BUDGET_DEPENDENCY', 'תקציב שנתי לפי תקינה מותר רק לכללים 34–37 המחוברים לכלל 74.', { month: key, daycare: daycare.display_name, categoryCode: code });
        else addIssue('UNSUPPORTED_BUDGET_METHOD', `שיטת התקציב ${method || 'ללא קוד'} אינה נתמכת.`, { month: key, daycare: daycare.display_name });
        if (budget != null) expenseRows.push({ type: 'expense', month: key, allocationUnitId: daycare.allocation_unit_id, daycareId: daycare.daycare_id, daycare: daycare.display_name, category: categoryById.get(rule.budget_category_id)?.display_name || '', categoryCode: categoryById.get(rule.budget_category_id)?.budget_category_code || '', method, rate, children, activeClassrooms: activeClassrooms.length, budgetStaffFte, workdays, budget: moneyRound(budget) });
      }
      rows.push(...classroomRows, ...fixedRows, ...expenseRows, { type: 'daycare-month', month: key, allocationUnitId: daycare.allocation_unit_id, daycareId: daycare.daycare_id, daycare: daycare.display_name, children, activeClassrooms: activeClassrooms.length, requiredCaregivers: requiredStaff, operatingHours, holidayHours, requiredHours, monthlyRealisticStaffFte, annualBudgetStaffFte: annualBaseline ? budgetStaffFte : null, staffingRule73Key: monthlyStaffingRule?.rule_key || null, staffingRule74Key: annualBaselineRule?.rule_key || null, hourlyBudgetCost: staffingParameter?.hourly_budget_cost == null ? null : numberValue(staffingParameter.hourly_budget_cost), caregiverBudget: caregiverBudget == null ? null : moneyRound(caregiverBudget), fixedBudget: moneyRound(fixedBudget), payrollBudget: caregiverBudget == null ? null : moneyRound(caregiverBudget + fixedBudget), tuitionBudget: moneyRound(tuitionBudget), expenseBudget: moneyRound(expenseRows.reduce((total, row) => total + row.budget, 0)) });
    }

    const selectedOfficeUnits = (data.allocationUnits || data.units || []).filter((unit) => (includeAllUnits || selectedUnitIds.has(unit.allocation_unit_id)) && unit.lifecycle_status === 'ACTIVE' && unit.allocation_unit_type === 'OFFICE');
    if (selectedOfficeUnits.length) {
      const allActiveClassroomIds = new Set(data.classrooms.filter((room) => room.lifecycle_status === 'ACTIVE' && inDateRange(key, room.effective_from, room.effective_to)).map((room) => room.classroom_id));
      const organizationChildren = data.enrollment.filter((item) => monthKey(item.reporting_month) === key && allActiveClassroomIds.has(item.classroom_id)).reduce((total, item) => total + numberValue(item.children_count), 0);
      for (const office of selectedOfficeUnits) {
        const officeRules = data.budgetRules.filter((rule) => rule.school_year_id === options.schoolYearId && rule.display_scope === 'OFFICE' && rule.allocation_unit_id === office.allocation_unit_id && ruleActive(rule, key));
        for (const rule of officeRules) {
          if (rule.calculation_method !== 'PER_CHILD') { addIssue('UNSUPPORTED_BUDGET_METHOD', `שיטת התקציב ${rule.calculation_method || 'ללא קוד'} אינה נתמכת.`, { month: key, daycare: office.display_name }); continue; }
          rows.push({ type: 'expense', month: key, allocationUnitId: office.allocation_unit_id, daycareId: null, daycare: office.display_name, category: categoryById.get(rule.budget_category_id)?.display_name || '', categoryCode: categoryById.get(rule.budget_category_id)?.budget_category_code || '', method: rule.calculation_method, rate: numberValue(rule.parameter_1), children: organizationChildren, activeClassrooms: allActiveClassroomIds.size, budget: moneyRound(organizationChildren * numberValue(rule.parameter_1)) });
        }
      }
    }
  }

  return { rows, issues };
}

export function summarizeBudget(model) {
  const daycareMonths = model.rows.filter((row) => row.type === 'daycare-month');
  const value = (field) => daycareMonths.some((row) => row[field] == null) ? null : moneyRound(daycareMonths.reduce((total, row) => total + numberValue(row[field]), 0));
  const expenseBudget = moneyRound(model.rows.filter((row) => row.type === 'expense').reduce((total, row) => total + numberValue(row.budget), 0));
  return { tuitionBudget: value('tuitionBudget'), expenseBudget, caregiverBudget: value('caregiverBudget'), fixedBudget: value('fixedBudget'), payrollBudget: value('payrollBudget'), requiredHours: value('requiredHours'), issues: model.issues };
}
