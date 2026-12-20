function normalizeNumber(value, fallback) {
  const number = Number(value);
  return Number.isFinite(number) ? number : fallback;
}

function roundMoney(value) {
  return Math.round(value * 100) / 100;
}

function applyMaxDailyCap(baseFee, durationMinutes, rule) {
  const maxDailyPrice = normalizeNumber(rule.maxDailyPrice, 0);
  if (maxDailyPrice <= 0) {
    return baseFee;
  }

  const capPeriodMinutes = rule.chargeType === "flat"
    ? Math.max(1, normalizeNumber(rule.flatDurationMinutes || rule.packageMinutes, 1440))
    : 1440;
  const capPeriods = Math.max(1, Math.ceil(Math.max(1, durationMinutes) / capPeriodMinutes));
  return Math.min(baseFee, maxDailyPrice * capPeriods);
}

function calculateSimpleFee(durationMinutes, pricing) {
  const freeMinutes = normalizeNumber(pricing.freeMinutes, 0);
  const billingUnitMinutes = Math.max(1, normalizeNumber(pricing.billingUnitMinutes, 60));
  const unitPrice = Math.max(0, normalizeNumber(pricing.unitPrice, 0));
  const billableMinutes = Math.max(0, durationMinutes - freeMinutes);

  if (billableMinutes <= 0) {
    return 0;
  }

  const units = Math.ceil(billableMinutes / billingUnitMinutes);
  const rawFee = units * unitPrice;
  return Math.max(rawFee, normalizeNumber(pricing.minCharge, 0));
}

function calculateFlatFee(durationMinutes, pricing) {
  const freeMinutes = normalizeNumber(pricing.freeMinutes, 0);
  const flatDurationMinutes = Math.max(1, normalizeNumber(
    pricing.flatDurationMinutes || pricing.packageMinutes,
    1440
  ));
  const flatPrice = Math.max(0, normalizeNumber(
    pricing.flatPrice != null ? pricing.flatPrice : pricing.packagePrice,
    0
  ));
  const billableMinutes = Math.max(0, durationMinutes - freeMinutes);
  const repeats = pricing.flatRepeat === false ? 1 : Math.max(1, Math.ceil(billableMinutes / flatDurationMinutes));

  if (billableMinutes <= 0) {
    return 0;
  }

  return Math.max(repeats * flatPrice, normalizeNumber(pricing.minCharge, 0));
}

// 阶梯计费。每段的「停到第几分钟」(untilMinutes) 从入场开始算，和录入页、收费牌上
// 「前6小时5元，之后每小时2元」的说法一致；免费时长从计费时间里扣掉，不会把后面的段整体往后推。
// 「前6小时共5元」这种一口价段：billingUnitMinutes 等于这一段的长度（360）。
function calculateLadderFee(durationMinutes, pricing) {
  const freeMinutes = Math.max(0, normalizeNumber(pricing.freeMinutes, 0));
  if (durationMinutes - freeMinutes <= 0) {
    return 0;
  }

  const ladder = Array.isArray(pricing.ladder) ? pricing.ladder : [];
  let fee = 0;
  let stepStart = 0;

  for (let index = 0; index < ladder.length && stepStart < durationMinutes; index += 1) {
    const step = ladder[index] || {};
    const stepEnd = step.untilMinutes == null ? Infinity : normalizeNumber(step.untilMinutes, Infinity);
    if (stepEnd <= stepStart) {
      continue;
    }
    const minutesInStep = Math.max(0, Math.min(stepEnd, durationMinutes) - Math.max(stepStart, freeMinutes));
    if (minutesInStep > 0) {
      const billingUnitMinutes = Math.max(1, normalizeNumber(step.billingUnitMinutes, 60));
      const unitPrice = Math.max(0, normalizeNumber(step.unitPrice, 0));
      fee += Math.ceil(minutesInStep / billingUnitMinutes) * unitPrice;
    }
    stepStart = stepEnd;
  }

  // 最后一段也写了截止分钟、但停得更久：超出部分按最后一段的单价继续算。
  const remainingMinutes = durationMinutes - Math.max(stepStart, freeMinutes);
  if (remainingMinutes > 0) {
    const fallbackStep = ladder[ladder.length - 1] || {};
    const billingUnitMinutes = Math.max(1, normalizeNumber(fallbackStep.billingUnitMinutes, 60));
    const unitPrice = Math.max(0, normalizeNumber(fallbackStep.unitPrice, 0));
    fee += Math.ceil(remainingMinutes / billingUnitMinutes) * unitPrice;
  }

  return Math.max(fee, normalizeNumber(pricing.minCharge, 0));
}

function hasPriceValue(value) {
  return value !== null && value !== undefined && String(value).trim() !== "" && Number.isFinite(Number(value));
}

// 收费规则里是否填了价格。字段缺失视为“价格待补充”，明确填 0 才算免费。
function isPricingKnown(pricing, vehicleType) {
  if (!pricing || typeof pricing !== "object") {
    return false;
  }
  const rule = resolvePricingForVehicle(pricing, vehicleType || null);
  if (rule.chargeType === "flat") {
    return hasPriceValue(rule.flatPrice != null ? rule.flatPrice : rule.packagePrice);
  }
  if (Array.isArray(rule.ladder) && rule.ladder.length > 0) {
    return rule.ladder.some((step) => step && hasPriceValue(step.unitPrice));
  }
  return hasPriceValue(rule.unitPrice);
}

function calculateParkingFee(durationMinutes, pricing) {
  const safeDuration = Math.max(0, normalizeNumber(durationMinutes, 0));
  const rule = resolvePricingForVehicle(pricing, null);
  let baseFee;

  if (rule.chargeType === "flat") {
    baseFee = calculateFlatFee(safeDuration, rule);
  } else if (Array.isArray(rule.ladder) && rule.ladder.length > 0) {
    baseFee = calculateLadderFee(safeDuration, rule);
  } else {
    baseFee = calculateSimpleFee(safeDuration, rule);
  }

  const cappedFee = applyMaxDailyCap(baseFee, safeDuration, rule);

  return roundMoney(cappedFee);
}

function mergePricingRule(baseRule, overrideRule) {
  const base = baseRule || {};
  const override = overrideRule || {};
  return {
    ...base,
    ...override,
    ladder: override.ladder || base.ladder,
    pricingByVehicle: base.pricingByVehicle,
    flatRepeat: override.flatRepeat == null ? base.flatRepeat : override.flatRepeat
  };
}

function resolvePricingForVehicle(pricing, vehicleType) {
  const rule = pricing || {};
  const pricingByVehicle = rule.pricingByVehicle || {};
  const vehicleRule = vehicleType ? pricingByVehicle[vehicleType] : null;

  if (!vehicleRule) {
    return rule;
  }

  return mergePricingRule(rule, vehicleRule);
}

function calculateParkingFeeForVehicle(durationMinutes, pricing, vehicleType) {
  return calculateParkingFee(durationMinutes, resolvePricingForVehicle(pricing, vehicleType));
}

function formatMoney(value) {
  const fee = roundMoney(normalizeNumber(value, 0));
  if (fee === 0) {
    return "免费";
  }

  if (Number.isInteger(fee)) {
    return `${fee} 元`;
  }

  return `${fee.toFixed(2)} 元`;
}

function formatDuration(minutes) {
  const safeMinutes = Math.max(0, normalizeNumber(minutes, 0));
  const days = Math.floor(safeMinutes / 1440);
  const restAfterDays = safeMinutes % 1440;
  const hours = Math.floor(restAfterDays / 60);
  const restMinutes = restAfterDays % 60;
  const parts = [];

  if (days > 0) {
    parts.push(`${days}天`);
  }

  if (hours > 0) {
    parts.push(`${hours}小时`);
  }

  if (restMinutes > 0 || parts.length === 0) {
    parts.push(`${restMinutes}分钟`);
  }

  return parts.join("");
}

function describePricing(pricing) {
  const rule = resolvePricingForVehicle(pricing, null);
  return describePricingRule(rule);
}

function describeUnit(minutes) {
  return Number(minutes) === 60 ? "小时" : formatDuration(minutes);
}

// 把阶梯规则按实际计费方式写出来，例如「首1小时免费；前6小时共5元；6小时到1天每小时2元」。
function describeLadderRule(rule) {
  const freeMinutes = Math.max(0, normalizeNumber(rule.freeMinutes, 0));
  const parts = freeMinutes > 0 ? [`首${formatDuration(freeMinutes)}免费`] : [];
  let stepStart = 0;

  rule.ladder.forEach((rawStep) => {
    const step = rawStep || {};
    const stepEnd = step.untilMinutes == null ? Infinity : normalizeNumber(step.untilMinutes, Infinity);
    if (stepEnd <= stepStart) {
      return;
    }
    const unit = Math.max(1, normalizeNumber(step.billingUnitMinutes, 60));
    const price = Math.max(0, normalizeNumber(step.unitPrice, 0));
    let range;
    if (stepEnd === Infinity) {
      range = stepStart > 0 ? `${formatDuration(stepStart)}后` : "";
    } else {
      range = stepStart > 0 ? `${formatDuration(stepStart)}到${formatDuration(stepEnd)}` : `前${formatDuration(stepEnd)}`;
    }
    const priceText = stepEnd !== Infinity && unit >= stepEnd - stepStart
      ? `共${price}元`
      : `每${describeUnit(unit)}${price}元`;
    parts.push(`${range}${priceText}`);
    stepStart = stepEnd;
  });

  return parts.join("；");
}

// 「收费规则」展示的是实际参与计费的规则，不是收费牌原文（notes）。
// 原文和计费规则对不上时（比如把「前6小时5元」录成了每小时5元），看一眼就能发现；
// 原文在详情页另行展示。
function describePricingRule(rule) {
  if (!isPricingKnown(rule)) {
    return rule.notes || "收费规则待补充，欢迎去过的车主补充收费牌信息。";
  }

  if (rule.chargeType === "flat") {
    const freeMinutes = normalizeNumber(rule.freeMinutes, 0);
    const flatDurationMinutes = normalizeNumber(rule.flatDurationMinutes || rule.packageMinutes, 1440);
    const flatPrice = normalizeNumber(rule.flatPrice != null ? rule.flatPrice : rule.packagePrice, 0);
    const freeText = freeMinutes > 0 ? `${formatDuration(freeMinutes)}免费，` : "";
    const repeatText = rule.flatRepeat === false ? "按次" : `每${formatDuration(flatDurationMinutes)}`;
    return `${freeText}${repeatText}${flatPrice}元`;
  }

  if (Array.isArray(rule.ladder) && rule.ladder.length > 0) {
    return describeLadderRule(rule);
  }

  const freeMinutes = normalizeNumber(rule.freeMinutes, 0);
  const unitMinutes = normalizeNumber(rule.billingUnitMinutes, 60);
  const unitPrice = normalizeNumber(rule.unitPrice, 0);
  const freeText = freeMinutes > 0 ? `${formatDuration(freeMinutes)}免费，之后` : "";
  return `${freeText}每${describeUnit(unitMinutes)}${unitPrice}元`;
}

function describePricingForVehicle(pricing, vehicleType) {
  return describePricingRule(resolvePricingForVehicle(pricing, vehicleType));
}

module.exports = {
  isPricingKnown,
  calculateParkingFee,
  calculateParkingFeeForVehicle,
  describePricing,
  describePricingForVehicle,
  formatDuration,
  formatMoney,
  resolvePricingForVehicle
};
