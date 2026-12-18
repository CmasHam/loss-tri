/* Settings: edit these values before running the program. */
%let rt_input = WORK.IMPORT;
%let rt_output = WORK.TRIANGLE_UPDATED;
%let rt_valuation_year = 2025;
%let rt_snapshot = ;  /* Optional: imported balances at the target year-end. */

/*
Read the imported SAS EG triangle and write the rolled triangle to OUT.
The input layout is based on
loss-tri/data: Accident Year, 12 month, 24 month, ..., 132 month.
Accident Year is character, with an earlier-years row such as <2016.
For example, <2015 is indexed as AY 2014, so its 132 month is year-end 2024.

Use SNAPSHOT only if new year-end balances are available. It must contain
numeric accident_year and amount. Include all years below the new cutoff,
or their combined balance as accident_year=0. An explicit zero is retained.
*/
%macro update_case_triangle(triangle=, out=WORK.TRIANGLE_UPDATED, valuation_year=, snapshot=);
    %local first_year source_year input_ok old_varname column_renames year_heading month_labels;
    %local source_name result_name snapshot_name;

    %if %length(%superq(triangle)) = 0 or %length(%superq(out)) = 0 or
        %length(%superq(valuation_year)) = 0 %then %do;
        %put ERROR: Set TRIANGLE, OUT and VALUATION_YEAR.;
        %return;
    %end;
    %let source_name = %upcase(&triangle);
    %let result_name = %upcase(&out);
    %if %index(&source_name,.) = 0 %then %let source_name = WORK.&source_name;
    %if %index(&result_name,.) = 0 %then %let result_name = WORK.&result_name;
    %if &source_name = &result_name %then %do;
        %put ERROR: The output table must be different from the input table.;
        %return;
    %end;
    %if not %sysfunc(exist(&triangle, DATA)) %then %do;
        %put ERROR: The imported triangle table &triangle was not found.;
        %return;
    %end;
    %if %length(%superq(snapshot)) %then %do;
        %let snapshot_name = %upcase(&snapshot);
        %if %index(&snapshot_name,.) = 0 %then %let snapshot_name = WORK.&snapshot_name;
        %if &snapshot_name = &result_name %then %do;
            %put ERROR: The output table must be different from the snapshot table.;
            %return;
        %end;
        %if not %sysfunc(exist(&snapshot, DATA)) %then %do;
            %put ERROR: The imported snapshot table &snapshot was not found.;
            %return;
        %end;
    %end;

    %let old_varname = %sysfunc(getoption(validvarname, keyword));
    options validvarname=any;
    %let first_year = %eval(&valuation_year - 9);
    %let input_ok = 0;

    data work._rt_history;
        length column_names column_labels $2048 target_name year_value $32 source_heading $256;
        array headings[2] $256 heading_name heading_label;
        array input_columns[0:11] _temporary_;
        array input_types[0:11] $1 _temporary_;

        dsid = open("&triangle", "I");
        if dsid <= 0 then do;
            put "ERROR: Unable to open &triangle..";
            stop;
        end;

        /* Match the file headings and SAS import names such as _12_month. */
        do variable = 1 to attrn(dsid, 'nvars');
            heading_name = compress(upcase(varname(dsid, variable)), , 'kad');
            heading_label = compress(upcase(varlabel(dsid, variable)), , 'kad');
            slot = .;
            do heading = 1 to dim(headings) while (missing(slot));
                if headings[heading] in ('ACCIDENTYEAR', 'AY') then slot = 0;
                else if prxmatch('/^(X|DEV)?[0-9]+(MONTHS?)?$/', strip(headings[heading])) then do;
                    months = input(compress(headings[heading], , 'kd'), ?? best32.);
                    if months >= 12 and months <= 132 and mod(months, 12) = 0
                        then slot = months / 12;
                end;
            end;
            /* Use the first matching column when the right block repeats AY. */
            if not missing(slot) then do;
                if missing(input_columns[slot]) then do;
                    input_columns[slot] = variable;
                    input_types[slot] = vartype(dsid, variable);
                end;
            end;
        end;

        do slot = 0 to 11;
            if missing(input_columns[slot]) then do;
                if slot = 0 then put "ERROR: Accident Year or AY column was not found.";
                else do;
                    months = slot * 12;
                    put "ERROR: Missing development column for " months "months.";
                end;
                rc = close(dsid);
                stop;
            end;

            if slot = 0 then do;
                target_name = 'year_label';
                source_heading = coalescec(varlabel(dsid, input_columns[slot]),
                                           varname(dsid, input_columns[slot]));
                call symputx('year_heading', quote(trim(source_heading), "'"), 'L');
            end;
            else do;
                months = slot * 12;
                target_name = cats('dev', months);
                column_labels = catx(' ', column_labels,
                    cats(target_name, '=', quote(catx(' ', months, 'month'), "'")));
            end;
            if upcase(varname(dsid, input_columns[slot])) ne upcase(target_name) then
                column_names = catx(' ', column_names,
                    cats(target_name, '=', nliteral(varname(dsid, input_columns[slot]))));
        end;

        if input_types[0] ne 'C' then do;
            put "ERROR: Import Accident Year as character to preserve values such as <2016.";
            rc = close(dsid);
            stop;
        end;

        rc = fetch(dsid);
        do while (rc = 0);
            year_value = strip(getvarc(dsid, input_columns[0]));
            if not missing(year_value) then do;
                if char(year_value, 1) = '<' then do;
                    anchor_year = input(substr(year_value, 2), ?? best32.) - 1;
                    accident_year = 0;
                end;
                else do;
                    anchor_year = input(year_value, ?? best32.);
                    latest_year = max(latest_year, anchor_year);
                    accident_year = anchor_year;
                    if anchor_year < &first_year then accident_year = 0;
                end;

                if missing(anchor_year) or anchor_year < 1 or int(anchor_year) ne anchor_year then do;
                    put "ERROR: Invalid Accident Year value: " year_value;
                    rc = close(dsid);
                    stop;
                end;

                do slot = 1 to 11;
                    eval_year = anchor_year + slot - 1;
                    if eval_year >= %eval(&first_year - 1) and eval_year <= &valuation_year then do;
                        if input_types[slot] = 'N' then
                            amount = getvarn(dsid, input_columns[slot]);
                        else
                            amount = input(compress(getvarc(dsid, input_columns[slot]), ','), ?? best32.);
                        output;
                    end;
                end;
            end;
            rc = fetch(dsid);
        end;
        rc = close(dsid);

        if missing(latest_year) or latest_year > &valuation_year then do;
            put "ERROR: The target year cannot precede the latest detailed accident year.";
            stop;
        end;
        call symputx('source_year', latest_year, 'L');
        call symputx('column_renames', column_names, 'L');
        call symputx('month_labels', column_labels, 'L');
        call symputx('input_ok', 1, 'L');
        keep accident_year eval_year amount;
        stop;
    run;
    %if &syserr > 4 or &input_ok = 0 %then %goto finish;

    data work._rt_values;
        set work._rt_history(in=historical)
        %if %length(%superq(snapshot)) %then %do;
            &snapshot(keep=accident_year amount)
        %end;
        ;
        from_snapshot = not historical;
        if historical then do;
            if eval_year > &source_year then delete;
        end;
        else do;
            if missing(accident_year) or accident_year > &valuation_year then delete;
            if accident_year < &first_year then accident_year = 0;
            eval_year = &valuation_year;
        end;
    run;
    %if &syserr > 4 %then %goto finish;

    proc sql;
        create table work._rt_totals as
        select accident_year, eval_year, from_snapshot,
               case when count(amount) = count(*) then sum(amount)
                    else . end as amount
        from work._rt_values
        group by accident_year, eval_year, from_snapshot
        order by accident_year, eval_year, from_snapshot;
    quit;
    %if &sqlrc ne 0 %then %goto finish;

    data work._rt_balances;
        set work._rt_totals;
        by accident_year eval_year;
        if last.eval_year;
    run;
    %if &syserr > 4 %then %goto finish;

    data work._rt_grid;
        do accident_year = 0, &first_year to &valuation_year;
            anchor_year = accident_year;
            if accident_year = 0 then anchor_year = &first_year - 1;
            do dev_month = 12 to 132 by 12;
                eval_year = anchor_year + dev_month / 12 - 1;
                output;
            end;
        end;
        keep accident_year dev_month eval_year;
    run;
    %if &syserr > 4 %then %goto finish;

    proc sql;
        create table work._rt_long as
        select g.accident_year, g.dev_month, b.amount
        from work._rt_grid as g
        left join work._rt_balances as b
          on g.accident_year = b.accident_year and g.eval_year = b.eval_year
        order by g.accident_year, g.dev_month;
    quit;
    %if &sqlrc ne 0 %then %goto finish;

    proc transpose data=work._rt_long out=work._rt_wide(drop=_name_) prefix=dev;
        by accident_year;
        id dev_month;
        var amount;
    run;
    %if &syserr > 4 %then %goto finish;

    data &out;
        length year_label $32;
        set work._rt_wide(rename=(accident_year=_row_key));
        if _row_key = 0 then year_label = cats('<', &first_year);
        else year_label = put(_row_key, 4.);
        label year_label=&year_heading &month_labels;
        drop _row_key;
        %if %length(%superq(column_renames)) %then %do;
            rename &column_renames;
        %end;
    run;

%finish:
    options &old_varname;
%mend;

%update_case_triangle(
    triangle=&rt_input,
    out=&rt_output,
    valuation_year=&rt_valuation_year,
    snapshot=&rt_snapshot
);
