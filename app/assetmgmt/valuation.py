"""Income-approach valuation.

    NOI   = gross annual rent (rent roll) - property taxes - maintenance & insurance
    Value = NOI / cap rate

Maintenance & insurance can be expressed two ways (chosen per property):

* ``gross_rent``  - a percentage of gross annual rent:
      M&I   = rate * rent
      Value = (rent - taxes - rate * rent) / cap
* ``asset_value`` - a percentage of the asset's value (the "1% rule"). Value then
  appears on both sides of the equation and is solved directly:
      Value = (rent - taxes - rate * Value) / cap
      Value = (rent - taxes) / (cap + rate)
"""
from __future__ import annotations

from dataclasses import dataclass
from decimal import ROUND_HALF_UP, Decimal

CENTS = Decimal("0.01")


@dataclass(frozen=True)
class Valuation:
    gross_annual_rent: Decimal
    property_taxes: Decimal
    maintenance_insurance: Decimal
    net_operating_income: Decimal
    cap_rate: Decimal
    expense_rate: Decimal
    expense_basis: str
    asset_value: Decimal


def _money(value: Decimal) -> Decimal:
    return value.quantize(CENTS, rounding=ROUND_HALF_UP)


def calculate_valuation(
    gross_annual_rent: Decimal,
    property_taxes: Decimal,
    cap_rate: Decimal = Decimal("0.08"),
    expense_rate: Decimal = Decimal("0.01"),
    expense_basis: str = "gross_rent",
) -> Valuation:
    rent = Decimal(gross_annual_rent or 0)
    taxes = Decimal(property_taxes or 0)
    cap = Decimal(cap_rate)
    rate = Decimal(expense_rate or 0)

    if cap <= 0:
        raise ValueError("Cap rate must be greater than zero")

    if expense_basis == "asset_value":
        value = (rent - taxes) / (cap + rate)
        maint = rate * value
    elif expense_basis == "gross_rent":
        maint = rate * rent
        value = (rent - taxes - maint) / cap
    else:
        raise ValueError(f"Unknown expense basis: {expense_basis}")

    noi = rent - taxes - maint
    return Valuation(
        gross_annual_rent=_money(rent),
        property_taxes=_money(taxes),
        maintenance_insurance=_money(maint),
        net_operating_income=_money(noi),
        cap_rate=cap,
        expense_rate=rate,
        expense_basis=expense_basis,
        asset_value=_money(value),
    )


def value_property(prop) -> Valuation:
    return calculate_valuation(
        prop.gross_annual_rent,
        prop.annual_property_taxes,
        prop.cap_rate,
        prop.expense_rate,
        prop.expense_basis,
    )
