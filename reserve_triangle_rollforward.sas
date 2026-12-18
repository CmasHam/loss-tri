/* Annual case reserve triangle: 10 accident years plus one earlier-years row. */
/* Run the demo as-is, or change the four settings to use your own data. */
data work.demo_case_2025;
    input accident_year dev12 dev24 dev36 dev48 dev60 dev72 dev84 dev96 dev108 dev120;
    datalines;
0    90  80 70 60 50 40 30 20 10  5
2016 100 90 80 70 60 50 40 30 20 10
2017 110 100 90 80 70 60 50 40 30 .
2018 105 95 85 75 65 55 45 35 .  .
2019 115 105 95 85 75 65 55 .  .  .
2020 120 110 100 90 80 70 .  .  .  .
2021 125 115 105 95 85 .  .  .  .  .
2022 130 120 110 100 .  .  .  .  .  .
2023 120 80 45 .  .  .  .  .  .  .
2024 150 95 .  .  .  .  .  .  .  .
2025 180 .  .  .  .  .  .  .  .  .
;
run;

data work.demo_case_2026_snapshot;
    input accident_year amount;
    datalines;
2014 2
2015 1
2016 7
2017 20
2018 17
2019 40
2020 60
2021 75
2022 90
2023 20
2024 60
2025 110
2026 200
;
run;

%let valuation_year = 2026;
%let old_triangle = work.demo_case_2025;
%let new_snapshot = work.demo_case_2026_snapshot;
%let output_triangle = work.case_triangle_next;

%let first_year = %eval(&valuation_year - 9);
%let old_first_year = %eval(&first_year - 1);

/*
Old triangle: one row per accident_year, with numeric dev12, dev24, etc.
Use numeric accident_year=0 for any earlier-years subtotal. Its dev12
represents the same valuation year as dev12 of the prior window's first AY.
Other rows use actual accident years. Avoid overlap with the subtotal.

New snapshot: one row per actual accident year for the new year-end,
including years before the 10-year window. Amount is the outstanding
case reserve balance. An empty input with both variables leaves the new diagonal blank.
An already aggregated earlier-years row can use accident_year=0 if the
individual years it contains are excluded from the same input.
*/
data work._case_history;
    set &old_triangle;
    array old_cells[*] dev:;
    if missing(accident_year) then delete;

    anchor_year = accident_year;
    if accident_year = 0 then anchor_year = &old_first_year;
    if accident_year < &first_year then accident_year = 0;

    do column_index = 1 to dim(old_cells);
        source_dev_month = input(substr(vname(old_cells[column_index]), 4), best32.);
        eval_year = anchor_year + source_dev_month / 12 - 1;
        if eval_year >= &first_year and eval_year < &valuation_year then do;
            amount = old_cells[column_index];
            output;
        end;
    end;

    keep accident_year eval_year amount;
run;

data work._case_snapshot;
    set &new_snapshot(keep=accident_year amount);
    if missing(accident_year) or accident_year > &valuation_year then delete;
    if accident_year < &first_year then accident_year = 0;
    eval_year = &valuation_year;
run;

data work._case_values;
    set work._case_history work._case_snapshot;
run;

/* The earlier-years row shares valuation dates with the first detailed row. */
data work._case_grid;
    do accident_year = 0, &first_year to &valuation_year;
        anchor_year = max(accident_year, &first_year);
        do dev_month = 12 to 120 by 12;
            eval_year = anchor_year + dev_month / 12 - 1;
            output;
        end;
    end;
    keep accident_year dev_month eval_year;
run;

proc sql;
    create table work.case_triangle_long as
    select g.accident_year,
           g.dev_month,
           g.eval_year,
           case
               when count(v.amount) = count(*) then sum(v.amount)
               else .
           end as amount
    from work._case_grid as g
    left join work._case_values as v
      on g.accident_year = v.accident_year
     and g.eval_year = v.eval_year
    group by g.accident_year, g.dev_month, g.eval_year
    order by g.accident_year, g.dev_month;
quit;

proc transpose data=work.case_triangle_long
               out=work._case_wide(drop=_name_)
               prefix=dev;
    by accident_year;
    id dev_month;
    var amount;
run;

data &output_triangle;
    length accident_year_label $32;
    set work._case_wide;
    if accident_year = 0 then accident_year_label = cats("&first_year", '年以前');
    else accident_year_label = put(accident_year, 4.);
run;

proc print data=&output_triangle noobs;
    var accident_year_label dev12 dev24 dev36 dev48 dev60
                           dev72 dev84 dev96 dev108 dev120;
run;
