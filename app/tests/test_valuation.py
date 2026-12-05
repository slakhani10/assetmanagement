from decimal import Decimal

import pytest

from assetmgmt.valuation import calculate_valuation


def test_gross_rent_basis():
    v = calculate_valuation(Decimal("240000"), Decimal("30000"), Decimal("0.08"), Decimal("0.01"), "gross_rent")
    # NOI = 240,000 - 30,000 - 2,400 = 207,600 ; value = 207,600 / 0.08
    assert v.maintenance_insurance == Decimal("2400.00")
    assert v.net_operating_income == Decimal("207600.00")
    assert v.asset_value == Decimal("2595000.00")


def test_asset_value_basis_is_self_consistent():
    v = calculate_valuation(Decimal("240000"), Decimal("30000"), Decimal("0.08"), Decimal("0.01"), "asset_value")
    # Value = 210,000 / 0.09
    assert v.asset_value == Decimal("2333333.33")
    assert v.maintenance_insurance == Decimal("23333.33")
    # NOI / cap reproduces the value
    assert abs(v.net_operating_income / Decimal("0.08") - v.asset_value) < Decimal("0.10")


def test_zero_cap_rejected():
    with pytest.raises(ValueError):
        calculate_valuation(Decimal(1), Decimal(0), Decimal(0))
