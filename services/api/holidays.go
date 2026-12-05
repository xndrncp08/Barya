package main

import "time"

// albertaGeneralHolidays lists the general holidays in Alberta's Employment Standards Code for a year.
// Optional holidays (Heritage Day, Easter Monday, Boxing Day) are excluded; employers may grant them.
func albertaGeneralHolidays(year int) map[time.Time]string {
	day := func(month time.Month, d int) time.Time { return time.Date(year, month, d, 0, 0, 0, 0, time.UTC) }
	nth := func(month time.Month, weekday time.Weekday, n int) time.Time {
		first := day(month, 1)
		return first.AddDate(0, 0, (int(weekday)-int(first.Weekday())+7)%7+7*(n-1))
	}
	victoria := day(time.May, 24)
	victoria = victoria.AddDate(0, 0, -((int(victoria.Weekday()) + 6) % 7)) // the Monday on or before May 24
	return map[time.Time]string{
		day(time.January, 1):                "New Year's Day",
		nth(time.February, time.Monday, 3):  "Alberta Family Day",
		easter(year).AddDate(0, 0, -2):      "Good Friday",
		victoria:                            "Victoria Day",
		day(time.July, 1):                   "Canada Day",
		nth(time.September, time.Monday, 1): "Labour Day",
		nth(time.October, time.Monday, 2):   "Thanksgiving Day",
		day(time.November, 11):              "Remembrance Day",
		day(time.December, 25):              "Christmas Day",
	}
}

// easter returns Gregorian Easter Sunday (anonymous Gregorian algorithm).
func easter(year int) time.Time {
	a, b, c := year%19, year/100, year%100
	d, e := b/4, b%4
	f := (b + 8) / 25
	g := (b - f + 1) / 3
	h := (19*a + b - d - g + 15) % 30
	i, k := c/4, c%4
	l := (32 + 2*e + 2*i - h - k) % 7
	m := (a + 11*h + 22*l) / 451
	month := (h + l - 7*m + 114) / 31
	return time.Date(year, time.Month(month), (h+l-7*m+114)%31+1, 0, 0, 0, 0, time.UTC)
}

func isHoliday(date time.Time) bool {
	_, found := albertaGeneralHolidays(date.Year())[date]
	return found
}

// adjustPayDate moves a pay date off weekends and Alberta general holidays when the employer does so.
func adjustPayDate(date time.Time, rule string) time.Time {
	step := 0
	switch rule {
	case "previous_business_day":
		step = -1
	case "next_business_day":
		step = 1
	default:
		return date
	}
	for date.Weekday() == time.Saturday || date.Weekday() == time.Sunday || isHoliday(date) {
		date = date.AddDate(0, 0, step)
	}
	return date
}
