/*
Updates an existing SAS table in place. Change the settings at the end
to match the SAS EG tables already imported.

TRIANGLE: one row per numeric accident_year. Development columns are
numeric dev12, dev24, ..., dev120. Use accident_year=0 for the earlier-years
row, aligned to the same valuation years as the oldest detailed row.

SNAPSHOT is optional. Supply the new valuation date's outstanding case
reserves with numeric accident_year and amount. Rows for the same accident
year are summed. Use an explicit zero for a confirmed zero balance.
For a new earlier-years balance, supply the years below the cutoff or
one completed subtotal with accident_year=0.

The output has ten detailed years plus the earlier-years row.
*/
%macro update_case_triangle(triangle=, valuation_year=, snapshot=);
    %local source_year source_first_year first_year duplicate_years;

    %if %length(%superq(triangle)) = 0 %then %do;
        %put ERROR: Supply the imported SAS triangle table.;
        %return;
    %end;
    %if not %sysfunc(exist(&triangle, DATA)) %then %do;
        %put ERROR: The imported triangle table &triangle was not found.;
        %return;
    %end;
    %if %length(%superq(valuation_year)) = 0 %then %do;
        %put ERROR: Supply the target valuation year.;
        %return;
    %end;
    %if %length(%superq(snapshot)) %then %do;
        %if not %sysfunc(exist(&snapshot, DATA)) %then %do;
            %put ERROR: The imported snapshot table &snapshot was not found.;
            %return;
        %end;
    %end;

    proc sql noprint;
        select max(accident_year),
               min(case when accident_year > 0 then accident_year else . end),
               count(*) - count(distinct accident_year)
        into :source_year trimmed, :source_first_year trimmed, :duplicate_years trimmed
        from &triangle;
    quit;
    %if &sqlrc ne 0 %then %return;
    %if %sysevalf(&source_year <= 0 or &source_year > &valuation_year)
        or &duplicate_years ne 0 %then %do;
        %put ERROR: The triangle must contain unique accident years and end no later than &valuation_year..;
        %return;
    %end;

    %let first_year = %eval(&valuation_year - 9);

    data work._rt_history;
        set &triangle(keep=accident_year dev:);
        array cells[*] dev:;
        anchor_year = accident_year;
        if accident_year = 0 then anchor_year = &source_first_year;
        if accident_year < &first_year then accident_year = 0;

        do column_index = 1 to dim(cells);
            months = input(substr(vname(cells[column_index]), 4), ?? best32.);
            eval_year = anchor_year + months / 12 - 1;
            if months >= 12 and mod(months, 12) = 0 and
               eval_year >= &first_year and eval_year <= &source_year then do;
                amount = cells[column_index];
                output;
            end;
        end;
        keep accident_year eval_year amount;
    run;
    %if &syserr > 4 %then %return;

    data work._rt_values;
        set work._rt_history(in=historical)
        %if %length(%superq(snapshot)) %then %do;
            &snapshot(keep=accident_year amount)
        %end;
        ;
        from_snapshot = not historical;
        if from_snapshot then do;
            if missing(accident_year) or accident_year > &valuation_year then delete;
            if accident_year < &first_year then accident_year = 0;
            eval_year = &valuation_year;
        end;
    run;
    %if &syserr > 4 %then %return;

    proc sql;
        create table work._rt_totals as
        select accident_year, eval_year, from_snapshot,
               case when count(amount) = count(*) then sum(amount)
                    else . end as amount
        from work._rt_values
        group by accident_year, eval_year, from_snapshot
        order by accident_year, eval_year, from_snapshot;
    quit;
    %if &sqlrc ne 0 %then %return;

    /* For an already updated year, replace only balances supplied again. */
    data work._rt_balances;
        set work._rt_totals;
        by accident_year eval_year;
        if last.eval_year;
        drop from_snapshot;
    run;
    %if &syserr > 4 %then %return;

    data work._rt_grid;
        do accident_year = 0, &first_year to &valuation_year;
            anchor_year = max(accident_year, &first_year);
            do dev_month = 12 to 120 by 12;
                eval_year = anchor_year + dev_month / 12 - 1;
                output;
            end;
        end;
        keep accident_year dev_month eval_year;
    run;
    %if &syserr > 4 %then %return;

    proc sql;
        create table work._rt_long as
        select g.accident_year, g.dev_month, b.amount
        from work._rt_grid as g
        left join work._rt_balances as b
          on g.accident_year = b.accident_year and g.eval_year = b.eval_year
        order by g.accident_year, g.dev_month;
    quit;
    %if &sqlrc ne 0 %then %return;

    proc transpose data=work._rt_long out=work._rt_wide(drop=_name_) prefix=dev;
        by accident_year;
        id dev_month;
        var amount;
    run;
    %if &syserr > 4 %then %return;

    data &triangle;
        length accident_year_label $32;
        set work._rt_wide;
        if accident_year = 0 then accident_year_label = cats("&first_year", '年以前');
        else accident_year_label = put(accident_year, 4.);
    run;
%mend;

/* Replace WORK.IMPORT with your existing SAS EG triangle table name. */
%update_case_triangle(
    triangle=WORK.IMPORT,
    valuation_year=2026,
    snapshot=
);
