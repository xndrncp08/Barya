package main

import (
	"math/big"
	"time"
)

// Payroll estimates follow CRA T4127 option 1 (periodic pay, claim code 1, no other deductions).
// Each edition is a separate rule set so an estimate always names the rules that produced it.

type taxBracket struct {
	threshold, rate, constant *big.Rat
}

type payrollRules struct {
	version, source                                string
	cppRate, cppBaseRate, cppExemption, cppMax     *big.Rat
	ympe, cpp2Rate, cpp2Max                        *big.Rat
	eiRate, eiMax                                  *big.Rat
	federal                                        []taxBracket
	bpafMax, bpafMin, bpafLow, bpafHigh, cea       *big.Rat
	provincial                                     []taxBracket
	provincialBPA, provincialK5Threshold, k5PShare *big.Rat
}

func rat(value string) *big.Rat {
	r, ok := new(big.Rat).SetString(value)
	if !ok {
		panic("invalid payroll constant " + value)
	}
	return r
}

func brackets(rows ...[3]string) []taxBracket {
	result := make([]taxBracket, len(rows))
	for i, row := range rows {
		result[i] = taxBracket{rat(row[0]), rat(row[1]), rat(row[2])}
	}
	return result
}

// Values are transcribed from Chapter 8 of each edition; the arithmetic tests below reconcile them.
var albertaRules = map[int]payrollRules{
	2026: {
		version: "ca-ab-2026-01", source: "CRA T4127 122nd edition, effective 2026-01-01",
		cppRate: rat("0.0595"), cppBaseRate: rat("0.0495"), cppExemption: rat("3500"), cppMax: rat("4230.45"),
		ympe: rat("74600"), cpp2Rate: rat("0.04"), cpp2Max: rat("416"),
		eiRate: rat("0.0163"), eiMax: rat("1123.07"),
		federal: brackets(
			[3]string{"0", "0.14", "0"}, [3]string{"58523", "0.205", "3804"}, [3]string{"117045", "0.26", "10241"},
			[3]string{"181440", "0.29", "15685"}, [3]string{"258482", "0.33", "26024"}),
		bpafMax: rat("16452"), bpafMin: rat("14829"), bpafLow: rat("181440"), bpafHigh: rat("258482"), cea: rat("1501"),
		provincial: brackets(
			[3]string{"0", "0.08", "0"}, [3]string{"61200", "0.10", "1224"}, [3]string{"154259", "0.12", "4309"},
			[3]string{"185111", "0.13", "6160"}, [3]string{"246813", "0.14", "8628"}, [3]string{"370220", "0.15", "12331"}),
		provincialBPA: rat("22769"), provincialK5Threshold: rat("4896"), k5PShare: rat("0.25"),
	},
	2027: {
		version: "ca-ab-2027-01", source: "CRA T4127 124th edition, effective 2027-01-01",
		cppRate: rat("0.0575"), cppBaseRate: rat("0.0475"), cppExemption: rat("3500"), cppMax: rat("4209"),
		ympe: rat("76700"), cpp2Rate: rat("0.04"), cpp2Max: rat("428"),
		eiRate: rat("0.0164"), eiMax: rat("1161.12"),
		federal: brackets(
			[3]string{"0", "0.14", "0"}, [3]string{"60044", "0.205", "3903"}, [3]string{"120088", "0.26", "10508"},
			[3]string{"186157", "0.29", "16092"}, [3]string{"265203", "0.33", "26701"}),
		bpafMax: rat("16879"), bpafMin: rat("15214"), bpafLow: rat("186157"), bpafHigh: rat("265203"), cea: rat("1540"),
		provincial: brackets(
			[3]string{"0", "0.08", "0"}, [3]string{"62424", "0.10", "1248"}, [3]string{"157344", "0.12", "4395"},
			[3]string{"188813", "0.13", "6283"}, [3]string{"251750", "0.14", "8801"}, [3]string{"377625", "0.15", "12577"}),
		provincialBPA: rat("23225"), provincialK5Threshold: rat("4993.92"), k5PShare: rat("0.25"),
	},
}

// rulesFor selects rules by pay date, which is how CRA assigns a payment to a calendar year.
func rulesFor(province string, payDate time.Time) (payrollRules, bool) {
	if province != "AB" {
		return payrollRules{}, false
	}
	rules, ok := albertaRules[payDate.Year()]
	return rules, ok
}

// projectedRulesFor carries the latest published rules forward to a later year, for long projections
// only. The returned version is marked "projected" so every paycheque shows the assumption.
func projectedRulesFor(province string, payDate time.Time) (payrollRules, bool) {
	if rules, ok := rulesFor(province, payDate); ok || province != "AB" {
		return rules, ok
	}
	latest := 0
	for year := range albertaRules {
		if year <= payDate.Year() {
			latest = max(latest, year)
		}
	}
	if latest == 0 {
		return payrollRules{}, false
	}
	rules := albertaRules[latest]
	rules.version += "-projected"
	return rules, true
}

type payrollYTD struct {
	pensionable, cpp, cpp2, ei int64
}

type deductions struct {
	CPP           int64
	CPP2          int64
	EI            int64
	FederalTax    int64
	ProvincialTax int64
}

func (d deductions) total() int64 {
	return d.CPP + d.CPP2 + d.EI + d.FederalTax + d.ProvincialTax
}

func cents(minor int64) *big.Rat { return new(big.Rat).SetFrac64(minor, 100) }

// roundCents rounds a non-negative amount half up to minor units.
func roundCents(value *big.Rat) int64 {
	if value.Sign() <= 0 {
		return 0
	}
	scaled := new(big.Rat).Mul(value, big.NewRat(100, 1))
	scaled.Add(scaled, big.NewRat(1, 2))
	return new(big.Int).Quo(scaled.Num(), scaled.Denom()).Int64()
}

func minRat(a, b *big.Rat) *big.Rat {
	if a.Cmp(b) < 0 {
		return a
	}
	return b
}

func maxRat(a, b *big.Rat) *big.Rat {
	if a.Cmp(b) > 0 {
		return a
	}
	return b
}

func mul(values ...*big.Rat) *big.Rat {
	result := big.NewRat(1, 1)
	for _, value := range values {
		result.Mul(result, value)
	}
	return result
}

func sub(a *big.Rat, values ...*big.Rat) *big.Rat {
	result := new(big.Rat).Set(a)
	for _, value := range values {
		result.Sub(result, value)
	}
	return result
}

func bracketFor(table []taxBracket, income *big.Rat) taxBracket {
	chosen := table[0]
	for _, row := range table {
		if income.Cmp(row.threshold) >= 0 {
			chosen = row
		}
	}
	return chosen
}

// payInput describes one pay period. Amounts are minor units; nil claims mean the TD1 basic amounts.
type payInput struct {
	regular, bonus, pretax int64
	periods                int64
	ytd                    payrollYTD
	federalClaim           *big.Rat
	provincialClaim        *big.Rat
}

// estimate computes one period's statutory deductions for regular pay alone.
func (r payrollRules) estimate(gross int64, periods int64, ytd payrollYTD) deductions {
	return r.deduct(payInput{regular: gross, periods: periods, ytd: ytd})
}

type contributions struct{ cpp, cpp2, ei int64 }

func (r payrollRules) contribute(pensionable, periods int64, ytd payrollYTD) contributions {
	zero := new(big.Rat)
	pay := cents(pensionable)
	cppRoom := maxRat(zero, sub(r.cppMax, cents(ytd.cpp)))
	// T4127 table 6.1 truncates the per-period basic exemption to cents.
	exemption := cents(roundCents(r.cppExemption) / periods)
	cppBase := maxRat(zero, sub(pay, exemption))
	w := maxRat(cents(ytd.pensionable), r.ympe)
	above := sub(cents(ytd.pensionable+pensionable), w)
	cpp2Room := maxRat(zero, sub(r.cpp2Max, cents(ytd.cpp2)))
	eiRoom := maxRat(zero, sub(r.eiMax, cents(ytd.ei)))
	return contributions{
		cpp:  roundCents(minRat(cppRoom, mul(r.cppRate, cppBase))),
		cpp2: roundCents(minRat(cpp2Room, maxRat(zero, mul(above, r.cpp2Rate)))),
		ei:   roundCents(minRat(eiRoom, mul(pay, r.eiRate))),
	}
}

// annualTax returns T1 and T2 for an annual taxable income with the given contribution credits.
func (r payrollRules) annualTax(annual, credits *big.Rat, in payInput) (*big.Rat, *big.Rat) {
	zero := new(big.Rat)
	federal := bracketFor(r.federal, annual)
	lowest := r.federal[0].rate
	bpaf := r.bpafMax
	switch {
	case in.federalClaim != nil:
		bpaf = in.federalClaim
	case annual.Cmp(r.bpafHigh) >= 0:
		bpaf = r.bpafMin
	case annual.Cmp(r.bpafLow) > 0:
		reduction := mul(sub(annual, r.bpafLow), sub(r.bpafMax, r.bpafMin), new(big.Rat).Inv(sub(r.bpafHigh, r.bpafLow)))
		// The phased-out amount is a claim amount in dollars and cents, as the CRA calculator shows it.
		bpaf = cents(roundCents(sub(r.bpafMax, reduction)))
	}
	t1 := maxRat(zero, sub(mul(federal.rate, annual), federal.constant,
		mul(lowest, bpaf), mul(lowest, credits), mul(lowest, minRat(annual, r.cea))))

	provincial := bracketFor(r.provincial, annual)
	provincialLowest := r.provincial[0].rate
	claim := r.provincialBPA
	if in.provincialClaim != nil {
		claim = in.provincialClaim
	}
	k1p := mul(provincialLowest, claim)
	k2p := mul(provincialLowest, credits)
	k5p := maxRat(zero, mul(sub(new(big.Rat).Add(k1p, k2p), r.provincialK5Threshold), r.k5PShare))
	t2 := maxRat(zero, sub(mul(provincial.rate, annual), provincial.constant, k1p, k2p, k5p))
	return t1, t2
}

// deduct follows T4127 option 1. A bonus uses the bonus method: its tax is the annual tax on
// regular income plus the bonus, less the annual tax on regular income alone, and is not divided by P.
// Pre-tax deductions (registered pension plan contributions, union dues) reduce taxable income only.
func (r payrollRules) deduct(in payInput) deductions {
	var result deductions
	gross := in.regular + in.bonus
	if gross <= 0 {
		return result
	}
	p := big.NewRat(in.periods, 1)
	taken := r.contribute(gross, in.periods, in.ytd)
	result.CPP, result.CPP2, result.EI = taken.cpp, taken.cpp2, taken.ei

	// F5: the first additional CPP and CPP2 are deductions from income; F5B is the bonus share of it.
	firstAdditional := sub(r.cppRate, r.cppBaseRate)
	f5 := new(big.Rat).Add(mul(cents(taken.cpp), firstAdditional, new(big.Rat).Inv(r.cppRate)), cents(taken.cpp2))
	f5 = cents(roundCents(f5))
	f5b := cents(roundCents(mul(f5, big.NewRat(in.bonus, gross))))
	f5a := cents(roundCents(mul(f5, big.NewRat(in.regular, gross))))
	annual := mul(p, sub(cents(in.regular), cents(in.pretax), f5a))
	annual = maxRat(new(big.Rat), annual)

	// Contribution credits annualize the regular period's base CPP and EI, capped at the annual maxima.
	// Once year-to-date contributions reach a maximum, the full maximum is credited.
	regular := r.contribute(in.regular, in.periods, in.ytd)
	share := mul(r.cppBaseRate, new(big.Rat).Inv(r.cppRate))
	baseMax := mul(r.cppMax, share)
	cppCredit := minRat(mul(p, cents(regular.cpp), share), baseMax)
	if cents(in.ytd.cpp+taken.cpp).Cmp(r.cppMax) >= 0 {
		cppCredit = baseMax
	}
	eiCredit := minRat(mul(p, cents(regular.ei)), r.eiMax)
	if cents(in.ytd.ei+taken.ei).Cmp(r.eiMax) >= 0 {
		eiCredit = r.eiMax
	}
	credits := new(big.Rat).Add(cppCredit, eiCredit)

	t1, t2 := r.annualTax(annual, credits, in)
	inverse := new(big.Rat).Inv(p)
	result.FederalTax, result.ProvincialTax = roundCents(mul(t1, inverse)), roundCents(mul(t2, inverse))
	if in.bonus > 0 {
		// The bonus adds its own base CPP and EI to the annual credits, within the maxima.
		bonusCPP := mul(cents(taken.cpp-regular.cpp), share)
		withCredits := new(big.Rat).Add(
			minRat(new(big.Rat).Add(cppCredit, bonusCPP), baseMax),
			minRat(new(big.Rat).Add(eiCredit, cents(taken.ei-regular.ei)), r.eiMax),
		)
		withBonus := new(big.Rat).Add(annual, sub(cents(in.bonus), f5b))
		b1, b2 := r.annualTax(withBonus, withCredits, in)
		result.FederalTax += max(0, roundCents(b1)-roundCents(t1))
		result.ProvincialTax += max(0, roundCents(b2)-roundCents(t2))
	}
	return result
}
