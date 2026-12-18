/* Settings: use the rolled triangle, or set LDF_INPUT to the imported table. */
%let ldf_input = WORK.TRIANGLE_UPDATED;
%let ldf_output = WORK.LDF;

/*
Read cumulative amounts from the chosen triangle.
Write accident-year factors and four summary rows to OUT.
*/
%macro calculate_ldf(triangle=WORK.IMPORT, out=WORK.LDF);
    %local name_option calculation_ok factor_columns source_name result_name;

    %if %length(%superq(triangle)) = 0 or %length(%superq(out)) = 0 %then %do;
        %put ERROR: Set TRIANGLE and OUT.;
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
        %put ERROR: The imported triangle &triangle was not found.;
        %return;
    %end;

    %let name_option = %sysfunc(getoption(validvarname, keyword));
    %let calculation_ok = 0;
    %let factor_columns = '12-24month'n '24-36month'n '36-48month'n
                          '48-60month'n '60-72month'n '72-84month'n
                          '84-96month'n '96-108month'n '108-120month'n;
    options validvarname=any;

    data work._ldf_calculated;
        length 'Accident Year'n $32;
        array factors[9] &factor_columns;
        format &factor_columns 12.9;
        keep 'Accident Year'n &factor_columns;

        array headings[2] $256 heading_name heading_label;
        array columns[0:10] _temporary_;
        array types[0:10] $1 _temporary_;
        array amounts[10] _temporary_;

        array pair_counts[9] _temporary_;
        array factor_sums[9] _temporary_;
        array smallest[9] _temporary_;
        array largest[9] _temporary_;
        array earlier_sums[9] _temporary_;
        array later_sums[9] _temporary_;

        dataset_id = open("&triangle", 'I');
        if dataset_id <= 0 then do;
            put "ERROR: Unable to open &triangle..";
            stop;
        end;

        /* The first matching AY belongs to the left block. */
        do column_index = 1 to attrn(dataset_id, 'nvars');
            heading_name = compress(upcase(varname(dataset_id, column_index)), , 'kad');
            heading_label = compress(upcase(varlabel(dataset_id, column_index)), , 'kad');
            slot = .;

            do heading = 1 to dim(headings) while (missing(slot));
                if headings[heading] in ('ACCIDENTYEAR', 'AY') then slot = 0;
                else if prxmatch('/^(X|DEV)?[0-9]+(MONTHS?)?$/', strip(headings[heading])) then do;
                    months = input(compress(headings[heading], , 'kd'), ?? best32.);
                    if months >= 12 and months <= 120 and mod(months, 12) = 0
                        then slot = months / 12;
                end;
            end;
            if not missing(slot) then do;
                if missing(columns[slot]) then do;
                    columns[slot] = column_index;
                    types[slot] = vartype(dataset_id, column_index);
                end;
            end;
        end;

        do slot = 0 to 10;
            if missing(columns[slot]) then do;
                if slot = 0 then put 'ERROR: The Accident Year or AY column was not found.';
                else do;
                    months = slot * 12;
                    put 'ERROR: Missing cumulative amount column for ' months 'months.';
                end;
                rc = close(dataset_id);
                stop;
            end;
        end;

        rc = fetch(dataset_id);
        do while (rc = 0);
            if types[0] = 'C' then
                'Accident Year'n = strip(getvarc(dataset_id, columns[0]));
            else
                'Accident Year'n = strip(put(getvarn(dataset_id, columns[0]), best32.));

            /* Skip the earlier-years bucket and the right-side summary rows. */
            if prxmatch('/^[0-9]{4}$/', strip('Accident Year'n)) then do;
                do slot = 1 to 10;
                    if types[slot] = 'N' then
                        amounts[slot] = getvarn(dataset_id, columns[slot]);
                    else
                        amounts[slot] = input(compress(getvarc(dataset_id, columns[slot]), ','), ?? best32.);
                end;

                call missing(of factors[*]);
                do age = 1 to dim(factors);
                    earlier = amounts[age];
                    later = amounts[age + 1];
                    if n(earlier, later) = 2 and earlier ne 0 then do;
                        factors[age] = later / earlier;
                        pair_counts[age] = sum(pair_counts[age], 1);
                        factor_sums[age] = sum(factor_sums[age], factors[age]);
                        smallest[age] = min(smallest[age], factors[age]);
                        largest[age] = max(largest[age], factors[age]);
                        earlier_sums[age] = sum(earlier_sums[age], earlier);
                        later_sums[age] = sum(later_sums[age], later);
                    end;
                end;
                if n(of factors[*]) > 0 then output;
            end;
            rc = fetch(dataset_id);
        end;
        rc = close(dataset_id);

        do summary = 1 to 4;
            select (summary);
                when (1) 'Accident Year'n = '平均';
                when (2) 'Accident Year'n = '扣最大最小';
                when (3) 'Accident Year'n = '加權平均';
                when (4) 'Accident Year'n = '選定';
            end;

            do age = 1 to dim(factors);
                factors[age] = .;
                if pair_counts[age] > 0 then do;
                    select (summary);
                        when (1, 4) factors[age] = factor_sums[age] / pair_counts[age];
                        when (2) do;
                            if pair_counts[age] >= 3 then
                                factors[age] = (factor_sums[age] - smallest[age] - largest[age])
                                             / (pair_counts[age] - 2);
                        end;
                        when (3) do;
                            if earlier_sums[age] ne 0 then
                                factors[age] = later_sums[age] / earlier_sums[age];
                        end;
                    end;
                end;
            end;
            output;
        end;

        call symputx('calculation_ok', 1, 'L');
        stop;
    run;

    %if &syserr <= 4 and &calculation_ok = 1 %then %do;
        data &out;
            set work._ldf_calculated;
        run;
    %end;

    options &name_option;
%mend;

%calculate_ldf(triangle=&ldf_input, out=&ldf_output);
