/* Settings: edit these values before running the program. */
%let rt_input = WORK.IMPORT;
%let rt_large = WORK.LARGE; /* Import the separate large-claim sheet (data format). Blank disables adjustment. */
%let rt_paid_tri = WORK.PAID_TRI;
%let rt_inc_tri = WORK.INC_TRI;
%let rt_paid_ldf = WORK.PAID_LDF;
%let rt_inc_ldf = WORK.INC_LDF;
%let rt_valuation_year = ;  /* Blank uses the cumulative claims year when available. */
%let rt_ay_count = 10;      /* Detailed accident years, excluding the earlier-years row. */
%let rt_snapshot = ;      /* Optional amount snapshot for a single triangle. */
%let rt_paid_snapshot = ; /* Optional override for the paid target-year diagonal. */
%let rt_incurred_snapshot = ; /* Optional override for the incurred target-year diagonal. */
%let rt_cumulative_year = ;   /* Override if the third block's year is absent from its header. */
%let rt_ldf_max_month = ;  /* Blank uses the end of the detailed AY window. */
%let rt_selected = MEAN;   /* MEAN, TRIMMED or WEIGHTED. */

/*
Read the imported SAS EG triangle and write separate triangle and LDF tables.
The source uses a character Accident Year (such as <2015) and annual
development columns. The old right-hand factors are recomputed from the new triangle.
Optional SNAPSHOT contains numeric accident_year and amount for the new year-end.
*/
%macro update_case_triangle(
    triangle=,
    out=WORK.TRIANGLE_UPDATED,
    ldf_out=WORK.LDF,
    valuation_year=,
    ay_count=10,
    snapshot=,
    cumulative=,
    ldf_max_month=,
    selected=MEAN,
    large=, large_kind=PAID
);
    %local first_year source_year old_varname column_renames year_heading month_labels stage;
    %local year_column year_type age_count age_months age_columns age_types;
    %local pair_count earlier_columns later_columns factor_columns selected_row;
    %local source_name result_name ldf_name snapshot_name;

    %if %length(%superq(triangle)) = 0 or %length(%superq(out)) = 0 or
        %length(%superq(ldf_out)) = 0 %then %do;
        %put ERROR: Set TRIANGLE, OUT and LDF_OUT.;
        %return;
    %end;
    %let source_name = %upcase(&triangle);
    %let result_name = %upcase(&out);
    %let ldf_name = %upcase(&ldf_out);
    %if %index(&source_name,.) = 0 %then %let source_name = WORK.&source_name;
    %if %index(&result_name,.) = 0 %then %let result_name = WORK.&result_name;
    %if %index(&ldf_name,.) = 0 %then %let ldf_name = WORK.&ldf_name;
    %if &source_name = &result_name or &source_name = &ldf_name or
        &result_name = &ldf_name %then %do;
        %put ERROR: The triangle input and the two output tables must be distinct.;
        %return;
    %end;
    %if not %sysfunc(exist(&triangle, DATA)) %then %do;
        %put ERROR: The imported triangle table &triangle was not found.;
        %return;
    %end;
    %if %length(%superq(snapshot)) %then %do;
        %let snapshot_name = %upcase(&snapshot);
        %if %index(&snapshot_name,.) = 0 %then %let snapshot_name = WORK.&snapshot_name;
        %if &snapshot_name = &result_name or &snapshot_name = &ldf_name %then %do;
            %put ERROR: The snapshot table must be different from both output tables.;
            %return;
        %end;
        %if not %sysfunc(exist(&snapshot, DATA)) %then %do;
            %put ERROR: The imported snapshot table &snapshot was not found.;
            %return;
        %end;
    %end;

    %if %length(%superq(ay_count)) = 0 %then %let ay_count = 10;
    %if %sysfunc(notdigit(%superq(ay_count))) %then %do;
        %put ERROR: AY_COUNT must be a positive integer.;
        %return;
    %end;
    %if &ay_count = 0 %then %do;
        %put ERROR: AY_COUNT must be a positive integer.;
        %return;
    %end;
    %if %length(%superq(valuation_year)) %then %do;
        %if %sysfunc(notdigit(%superq(valuation_year))) %then %do;
            %put ERROR: VALUATION_YEAR must be an integer.;
            %return;
        %end;
    %end;
    %if %length(%superq(ldf_max_month)) = 0 %then
        %let ldf_max_month = %sysfunc(max(24,%eval(12 * &ay_count)));
    %if %sysfunc(notdigit(%superq(ldf_max_month))) %then %do;
        %put ERROR: LDF_MAX_MONTH must be an annual development age, such as 120.;
        %return;
    %end;
    %if &ldf_max_month < 24 or %sysfunc(mod(&ldf_max_month,12)) ne 0 %then %do;
        %put ERROR: LDF_MAX_MONTH must be an annual development age, such as 120.;
        %return;
    %end;

    %let selected = %upcase(&selected);
    %if "&selected" = "MEAN" %then %let selected_row = 1;
    %else %if "&selected" = "TRIMMED" %then %let selected_row = 2;
    %else %if "&selected" = "WEIGHTED" %then %let selected_row = 3;
    %else %do;
        %put ERROR: SELECTED must be MEAN, TRIMMED or WEIGHTED.;
        %return;
    %end;

    %let old_varname = %sysfunc(getoption(validvarname, keyword));
    %let stage = _rt%substr(%sysfunc(datetime(),hex16.),7,10);
    options validvarname=any;

    /* Discover the source columns once, in their original order. */
    data work.&stage._columns;
        length source_name $32 source_label $256 source_type $1 target_name $32;
        array headings[2] $256 heading_label heading_name;
        dsid = open("&triangle", "I");
        if dsid <= 0 then do;
            put "ERROR: Unable to open &triangle..";
            stop;
        end;

        do source_column = 1 to attrn(dsid, 'nvars');
            source_name = varname(dsid, source_column);
            source_label = varlabel(dsid, source_column);
            source_type = vartype(dsid, source_column);
            heading_name = upcase(source_name);
            heading_label = upcase(source_label);
            dev_month = .;

            do heading = 1 to dim(headings) while (missing(dev_month));
                if prxmatch('/^(ACCIDENTYEAR|AY)((PAID|INCURRED)(LOSS)?)?[0-9]*$/',
                            compress(headings[heading], , 'kad')) then dev_month = 0;
                else if prxmatch('/^(X|DEV)?[_ ]*[0-9]+[_ ]*(MONTHS?)?$/',
                                 strip(headings[heading])) then do;
                    months = input(compress(headings[heading], , 'kd'), ?? best32.);
                    if months >= 12 and mod(months,12) = 0 then dev_month = months;
                end;
                else if prxmatch('/^[0-9]+[^0-9A-Z]+[0-9]+[_ ]*MONTHS?$/',
                                 strip(headings[heading])) then leave;
            end;

            if not missing(dev_month) then do;
                if dev_month = 0 then target_name = 'year_label';
                else target_name = cats('dev', dev_month);
                output;
            end;
        end;
        rc = close(dsid);
        keep source_column source_name source_label source_type dev_month target_name;
        stop;
    run;
    %if &syserr > 4 %then %goto finish;

    /* Prefer the first AY column if an imported sheet also contains old LDFs. */
    proc sort data=work.&stage._columns equals nodupkey;
        by dev_month;
    run;
    %if &syserr > 4 %then %goto finish;

    proc sql noprint;
        select source_column, source_type, quote(trim(coalescec(source_label, source_name)), "'")
        into :year_column trimmed, :year_type trimmed, :year_heading trimmed
        from work.&stage._columns
        where dev_month = 0;

        select count(*) into :age_count trimmed
        from work.&stage._columns
        where dev_month > 0;

        select dev_month, source_column, quote(source_type, "'")
        into :age_months separated by ' ', :age_columns separated by ' ', :age_types separated by ' '
        from work.&stage._columns
        where dev_month > 0
        order by dev_month;

        select cats(target_name, '=', nliteral(source_name))
        into :column_renames separated by ' '
        from work.&stage._columns
        where upcase(target_name) ne upcase(source_name);

        select cats(target_name, '=', quote(catx(' ', dev_month, 'month'), "'"))
        into :month_labels separated by ' '
        from work.&stage._columns
        where dev_month > 0;
    quit;
    %if &sqlrc ne 0 %then %goto finish;

    %if %length(%superq(year_column)) = 0 or &age_count = 0 %then %do;
        %put ERROR: The imported table must contain an AY column and annual development columns.;
        %goto finish;
    %end;
    %if &year_type ne C %then %do;
        %put ERROR: Import Accident Year as character to preserve values such as <2015.;
        %goto finish;
    %end;

    proc sql noprint;
        select earlier.target_name, later.target_name,
               nliteral(cats(earlier.dev_month, '-', later.dev_month, 'month'))
        into :earlier_columns separated by ' ', :later_columns separated by ' ',
             :factor_columns separated by ' '
        from work.&stage._columns as earlier
        inner join work.&stage._columns as later
          on later.dev_month = earlier.dev_month + 12
        where earlier.dev_month > 0 and later.dev_month <= &ldf_max_month
        order by earlier.dev_month;
    quit;
    %if &sqlrc ne 0 %then %goto finish;
    %let pair_count = &sqlobs;
    %if &pair_count = 0 or %length(%superq(factor_columns)) = 0 %then %do;
        %put ERROR: No adjacent development columns were found within LDF_MAX_MONTH.;
        %goto finish;
    %end;

    /* Convert each existing amount to an accident year and a valuation year. */
    data work.&stage._history;
        length year_value $32;
        array development_months[&age_count] _temporary_ (&age_months);
        array input_columns[&age_count] _temporary_ (&age_columns);
        array input_types[&age_count] $1 _temporary_ (&age_types);

        dsid = open("&triangle", "I");
        if dsid <= 0 then do;
            put "ERROR: Unable to open &triangle..";
            stop;
        end;
        rc = fetch(dsid);
        do while (rc = 0);
            year_value = strip(getvarc(dsid, &year_column));
            if not missing(year_value) then do;
                if char(year_value,1) = '<' then do;
                    anchor_year = input(substr(year_value,2), ?? best32.) - 1;
                    accident_year = 0;
                end;
                else do;
                    accident_year = input(year_value, ?? best32.);
                    anchor_year = accident_year;
                    latest_year = max(latest_year, accident_year);
                end;

                if missing(anchor_year) or anchor_year < 1 or int(anchor_year) ne anchor_year then do;
                    put "ERROR: Invalid Accident Year value: " year_value;
                    rc = close(dsid);
                    stop;
                end;

                do slot = 1 to dim(development_months);
                    eval_year = anchor_year + development_months[slot] / 12 - 1;
                    if input_types[slot] = 'N' then
                        amount = getvarn(dsid, input_columns[slot]);
                    else
                        amount = input(compress(getvarc(dsid, input_columns[slot]), ','), ?? best32.);
                    output;
                end;
            end;
            rc = fetch(dsid);
        end;
        rc = close(dsid);

        if missing(latest_year) then put 'ERROR: No detailed accident years were found.';
        else call symputx('source_year', latest_year, 'L');
        keep accident_year eval_year amount;
        stop;
    run;
    %if &syserr > 4 or %length(%superq(source_year)) = 0 %then %goto finish;

    %if %length(%superq(valuation_year)) = 0 %then %let valuation_year = %eval(&source_year + 1);
    %if &valuation_year < &source_year %then %do;
        %put ERROR: The target year cannot precede the latest detailed accident year.;
        %goto finish;
    %end;
    %let first_year = %eval(&valuation_year - &ay_count + 1);

    data work.&stage._values;
        set work.&stage._history(in=historical)
        %if %length(%superq(cumulative)) %then %do;
            &cumulative(in=embedded keep=accident_year eval_year amount)
        %end;
        %if %length(%superq(snapshot)) %then %do;
            &snapshot(keep=accident_year amount)
        %end;
        ;
        if historical then do;
            from_snapshot = 0;
            if eval_year > &source_year then delete;
        end;
        %if %length(%superq(cumulative)) %then %do;
            else if embedded then from_snapshot = 1;
        %end;
        else do;
            from_snapshot = 2;
            eval_year = &valuation_year;
        end;

        if missing(accident_year) or accident_year > &valuation_year or
           eval_year < %eval(&first_year - 1) or eval_year > &valuation_year then delete;
        if accident_year < &first_year then accident_year = 0;
    run;
    %if &syserr > 4 %then %goto finish;

    proc sql;
        create table work.&stage._totals as
        select accident_year, eval_year, from_snapshot,
               case when count(amount) = count(*) then sum(amount)
                    else . end as amount
        from work.&stage._values
        group by accident_year, eval_year, from_snapshot;
    quit;
    %if &sqlrc ne 0 %then %goto finish;

    data work.&stage._grid;
        array development_months[&age_count] _temporary_ (&age_months);
        do accident_year = 0, &first_year to &valuation_year;
            anchor_year = accident_year;
            if accident_year = 0 then anchor_year = &first_year - 1;
            do slot = 1 to dim(development_months);
                dev_month = development_months[slot];
                eval_year = anchor_year + dev_month / 12 - 1;
                output;
            end;
        end;
        keep accident_year dev_month eval_year;
    run;
    %if &syserr > 4 %then %goto finish;

    proc sql;
        create table work.&stage._long as
        select g.accident_year, g.dev_month,
               case when s.from_snapshot = 2 then s.amount
                    when c.from_snapshot = 1 then c.amount
                    else h.amount end as amount
        from work.&stage._grid as g
        left join work.&stage._totals as h
          on g.accident_year = h.accident_year and g.eval_year = h.eval_year
         and h.from_snapshot = 0
        left join work.&stage._totals as c
          on g.accident_year = c.accident_year and g.eval_year = c.eval_year
         and c.from_snapshot = 1
        left join work.&stage._totals as s
          on g.accident_year = s.accident_year and g.eval_year = s.eval_year
         and s.from_snapshot = 2
        order by g.accident_year, g.dev_month;
    quit;
    %if &sqlrc ne 0 %then %goto finish;

    proc transpose data=work.&stage._long out=work.&stage._wide(drop=_name_) prefix=dev;
        by accident_year;
        id dev_month;
        var amount;
    run;
    %if &syserr > 4 %then %goto finish;

    /* Adjust only the private LDF basis, never the published triangle. */
    %if %length(%superq(large)) %then %do;
        proc sql;
            create table work.&stage._basis as
            select t.accident_year, t.dev_month,
                   case when missing(t.amount) then .
                        else t.amount - coalesce(sum(
                        %if &large_kind = PAID %then %do;
                            l.paid
                        %end;
                        %else %do;
                            l.incurred
                        %end;
                        ),0) end as amount
            from work.&stage._long t
            left join &large l
              on t.accident_year=l.accident_year
             and t.dev_month=l.dev_month
            group by t.accident_year,t.dev_month,t.amount
            order by t.accident_year,t.dev_month;
        quit;
        %if &sqlrc ne 0 %then %goto finish;
        proc transpose data=work.&stage._basis out=work.&stage._ldfwide(drop=_name_) prefix=dev;
            by accident_year;
            id dev_month;
            var amount;
        run;
    %end;
    %else %do;
        data work.&stage._ldfwide;
            set work.&stage._wide;
        run;
    %end;
    %if &syserr > 4 %then %goto finish;

    /* Use the adjusted numeric triangle only for LDF calculations. */
    data work.&stage._ldf;
        length 'Accident Year'n $32;
        set work.&stage._ldfwide end=last_row;
        array earlier_amounts[&pair_count] &earlier_columns;
        array later_amounts[&pair_count] &later_columns;
        array factors[&pair_count] &factor_columns;
        format &factor_columns 12.9;
        keep 'Accident Year'n &factor_columns;

        array pair_counts[&pair_count] _temporary_;
        array factor_sums[&pair_count] _temporary_;
        array smallest[&pair_count] _temporary_;
        array largest[&pair_count] _temporary_;
        array earlier_sums[&pair_count] _temporary_;
        array later_sums[&pair_count] _temporary_;

        if accident_year > 0 then do;
            'Accident Year'n = put(accident_year, 4.);
            call missing(of factors[*]);
            do age = 1 to dim(factors);
                earlier = earlier_amounts[age];
                later = later_amounts[age];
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

        if last_row then do;
            do summary = 1 to 4;
                select (summary);
                    when (1) 'Accident Year'n = '平均';
                    when (2) 'Accident Year'n = '扣最大最小';
                    when (3) 'Accident Year'n = '加權平均';
                    when (4) 'Accident Year'n = '選定';
                end;

                method = summary;
                if summary = 4 then method = &selected_row;

                do age = 1 to dim(factors);
                    factors[age] = .;
                    if pair_counts[age] > 0 then do;
                        select (method);
                            when (1) factors[age] = factor_sums[age] / pair_counts[age];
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
        end;
    run;
    %if &syserr > 4 %then %goto finish;

    data &out;
        length year_label $32;
        set work.&stage._wide(rename=(accident_year=_row_key));
        if _row_key = 0 then year_label = cats('<', &first_year);
        else year_label = put(_row_key, 4.);
        label year_label=&year_heading &month_labels;
        drop _row_key;
        %if %length(%superq(column_renames)) %then %do;
            rename &column_renames;
        %end;
    run;

    %if &syserr > 4 %then %goto finish;

    data &ldf_out;
        set work.&stage._ldf;
    run;

%finish:
    /* Remove only the work tables created by this run. */
    proc datasets library=work nolist nowarn;
        delete &stage._columns &stage._history &stage._values &stage._totals &stage._grid
               &stage._long &stage._wide &stage._basis &stage._ldfwide &stage._ldf / memtype=data;
    quit;

    options &old_varname;
%mend;

/* Split adjacent paid, incurred and cumulative sections by their AY headers. */
%macro run_reserve(
    triangle=, paid_out=, incurred_out=, paid_ldf_out=, incurred_ldf_out=,
    valuation_year=, ay_count=, snapshot=, paid_snapshot=, incurred_snapshot=,
    cumulative_year=, ldf_max_month=, selected=, large=
);
    %local stage old_varname names_ok
           paid_count incurred_count paid_keep incurred_keep paid_renames incurred_renames
           source_year target_year paid_ay incurred_ay cumulative_ay prior_paid current_paid
           cumulative_incurred paid_cumulative incurred_cumulative has_cumulative large_long;

    %let names_ok = 0;
    data _null_;
        length table_name $128;
        array settings[8] $32 _temporary_
            ('triangle' 'snapshot' 'paid_snapshot' 'incurred_snapshot'
             'paid_out' 'incurred_out' 'paid_ldf_out' 'incurred_ldf_out');
        array tables[8] $128 _temporary_;

        do slot = 1 to dim(settings);
            table_name = upcase(strip(symget(settings[slot])));
            if missing(table_name) then do;
                if slot = 1 or slot > 4 then do;
                    put 'ERROR: Set the input triangle and all four output tables.';
                    stop;
                end;
            end;
            else do;
                if index(table_name,'.') = 0 then table_name = cats('WORK.',table_name);
                if slot > 4 then do;
                    do prior = 1 to slot - 1;
                        if table_name = tables[prior] then do;
                            put 'ERROR: Each output needs a distinct name, different from the inputs. '
                                table_name=;
                            stop;
                        end;
                    end;
                end;
                tables[slot] = table_name;
            end;
        end;

        call symputx('names_ok',1,'L');
        stop;
    run;
    %if &syserr > 4 or &names_ok = 0 %then %return;
    %if not %sysfunc(exist(&triangle,DATA)) %then %do;
        %put ERROR: The imported table &triangle was not found.;
        %return;
    %end;

    %let old_varname = %sysfunc(getoption(validvarname,keyword));
    /* Leave room for snapshot and triangle suffixes within SAS's 32-byte limit. */
    %let stage = _rc%substr(%sysfunc(datetime(),hex16.),7,10);
    options validvarname=any;

    /* Large claims: two adjacent equal-width blocks, claim label then annual ages.
       Paid is incremental; outstanding is a closing balance.
       Blank later cells carry the last known balance and imply no further payment. */
    %if %length(%superq(large)) %then %do;
        %if not %sysfunc(exist(&large,DATA)) %then %do;
            %put ERROR: Import the large-claim sheet as &large or clear RT_LARGE.;
            %goto done;
        %end;
        data work.&stage._large;
            length claim other $256 raw $64;
            dsid=open("&large","I");
            if dsid<=0 then stop;
            nv=attrn(dsid,'NVARS');
            half=nv/2;
            if mod(nv,2) ne 0 or half<2 then do;
                put 'ERROR: Large claims require two equal-width blocks.';
                rc=close(dsid);
                abort cancel;
            end;
            do while(fetch(dsid)=0);
                claim=strip(getvarc(dsid,1));
                if missing(claim) then continue;
                other=strip(getvarc(dsid,half+1));
                if claim ne other then do;
                    put 'ERROR: Large paid and outstanding claim labels differ.' claim= other=;
                    abort cancel;
                end;
                pos=prxmatch('/[12][0-9]{3}\s*AY/i',claim);
                if pos=0 then do;
                    put 'ERROR: Missing accident year in large claim label.' claim=;
                    abort cancel;
                end;
                accident_year=input(substr(claim,pos,4),4.);
                paid=0; outstanding=0;
                do slot=2 to half;
                    dev_month=12*(slot-1);
                    col=slot;
                    if vartype(dsid,col)='N' then delta=getvarn(dsid,col);
                    else delta=input(compress(getvarc(dsid,col),','),?? best32.);
                    col=half+slot;
                    if vartype(dsid,col)='N' then balance=getvarn(dsid,col);
                    else balance=input(compress(getvarc(dsid,col),','),?? best32.);
                    paid=sum(paid,delta);
                    if not missing(balance) then outstanding=balance;
                    incurred=paid+outstanding;
                    output;
                end;
                /* Carry final known balances through all possible detailed AY ages. */
                do dev_month=12*half to max(12*&ay_count,12*half) by 12;
                    output;
                end;
            end;
            rc=close(dsid);
            keep accident_year dev_month paid incurred;
            stop;
        run;
        %if &syserr > 4 %then %goto done;
        %let large_long=work.&stage._large;
    %end;

    data work.&stage._layout;
        length source_name $32 source_label heading $256 target_name $32;
        array headings[2] $256 raw_label raw_name;
        dsid = open("&triangle","I");
        if dsid <= 0 then do;
            put 'ERROR: Could not open the imported claims table.';
            stop;
        end;

        do source_column = 1 to attrn(dsid,'NVARS');
            source_name = varname(dsid,source_column);
            source_label = varlabel(dsid,source_column);
            raw_label = upcase(source_label);
            raw_name = upcase(source_name);
            dev_month = .;
            target_name = '';
            do candidate = 1 to dim(headings) while (missing(dev_month));
                heading = compress(headings[candidate], , 'kad');
                if prxmatch('/^(ACCIDENTYEAR|AY)((PAID|INCURRED)(LOSS)?)?[0-9]*$/',
                            strip(heading)) then do;
                    section + 1;
                    section_start = source_column;
                    dev_month = 0;
                    target_name = 'AY';
                end;
                else if prxmatch('/^(X|DEV)?[_ ]*[0-9]+[_ ]*(MONTHS?[_ ]*[0-9]*)?$/',
                                 strip(headings[candidate])) then do;
                    months = input(prxchange('s/^(X|DEV)?[_ ]*([0-9]+).*$/$2/',1,
                                             strip(headings[candidate])), ?? best32.);
                    if months >= 12 and mod(months,12) = 0 then do;
                        dev_month = months;
                        target_name = cats('dev',months);
                    end;
                end;
                else if prxmatch('/^[0-9]+[^0-9A-Z]+[0-9]+[_ ]*MONTHS?$/',
                                 strip(headings[candidate])) then leave;
            end;
            if section > 0 then do;
                section_column = source_column - section_start;
                output;
            end;
        end;
        rc = close(dsid);
        keep section section_column source_column source_name source_label dev_month target_name;
        stop;
    run;
    %if &syserr > 4 %then %goto done;

    proc sql noprint;
        select count(*) into :paid_count trimmed
        from work.&stage._layout where section=1 and dev_month>0;
        select count(*) into :incurred_count trimmed
        from work.&stage._layout where section=2 and dev_month>0;

        select nliteral(source_name)
        into :paid_keep separated by ' '
        from work.&stage._layout where section=1 and not missing(dev_month);
        select cats(nliteral(source_name),'=',target_name)
        into :paid_renames separated by ' '
        from work.&stage._layout
        where section=1 and not missing(dev_month) and upcase(source_name) ne upcase(target_name);
        select nliteral(source_name)
        into :incurred_keep separated by ' '
        from work.&stage._layout where section=2 and not missing(dev_month);
        select cats(nliteral(source_name),'=',target_name)
        into :incurred_renames separated by ' '
        from work.&stage._layout
        where section=2 and not missing(dev_month) and upcase(source_name) ne upcase(target_name);

        select coalesce(max(case when section=1 and section_column=0 then source_column end),0),
               coalesce(max(case when section=2 and section_column=0 then source_column end),0),
               coalesce(max(case when section=3 and section_column=0 then source_column end),0),
               coalesce(max(case when section=3 and section_column=1 then source_column end),0),
               coalesce(max(case when section=3 and section_column=3 then source_column end),0),
               coalesce(max(case when section=3 and section_column=5 then source_column end),0)
        into :paid_ay trimmed, :incurred_ay trimmed, :cumulative_ay trimmed,
             :prior_paid trimmed, :current_paid trimmed, :cumulative_incurred trimmed
        from work.&stage._layout;
    quit;
    %if &sqlrc ne 0 %then %goto done;

    /* A legacy single triangle still uses the original input and outputs. */
    %if &incurred_count = 0 %then %do;
        %update_case_triangle(
            triangle=&triangle, out=&paid_out, ldf_out=&paid_ldf_out, valuation_year=&valuation_year,
            ay_count=&ay_count, snapshot=&snapshot, ldf_max_month=&ldf_max_month, selected=&selected, large=&large_long, large_kind=PAID
        );
        %goto done;
    %end;
    %if &paid_count = 0 %then %do;
        %put ERROR: The first AY block does not contain a paid triangle.;
        %goto done;
    %end;
    %if %length(%superq(snapshot)) %then %do;
        %put ERROR: For two triangles, use RT_PAID_SNAPSHOT and RT_INCURRED_SNAPSHOT.;
        %goto done;
    %end;

    data work.&stage._paid;
        set &triangle(keep=&paid_keep
            %if %length(%superq(paid_renames)) %then %do;
                rename=(&paid_renames)
            %end;
        );
    run;
    %if &syserr > 4 %then %goto done;

    data work.&stage._incurred;
        set &triangle(keep=&incurred_keep
            %if %length(%superq(incurred_renames)) %then %do;
                rename=(&incurred_renames)
            %end;
        );
    run;
    %if &syserr > 4 %then %goto done;

    data _null_;
        set work.&stage._paid(keep=AY) work.&stage._incurred(keep=AY) end=last_row;
        retain latest;
        latest = max(latest, input(strip(AY), ?? best32.));
        if last_row and not missing(latest) then call symputx('source_year', latest, 'L');
    run;
    %if &syserr > 4 or %length(%superq(source_year)) = 0 %then %goto done;

    %let has_cumulative = 0;
    %if &cumulative_ay > 0 and &prior_paid > 0 and &current_paid > 0 and
        &cumulative_incurred > 0 %then %do;
        %let has_cumulative = 1;
        %if %length(%superq(cumulative_year)) = 0 %then %do;
            data _null_;
                set work.&stage._layout(where=(section=3 and section_column=3));
                heading = catx(' ', source_label, source_name);
                position = prxmatch('/[12][0-9]{3}/', strip(heading));
                if position > 0 then
                    call symputx('cumulative_year', substr(heading,position,4), 'L');
            run;
        %end;
        %if %length(%superq(cumulative_year)) = 0 %then %do;
            %put ERROR: Set RT_CUMULATIVE_YEAR to the year of the cumulative claims block.;
            %goto done;
        %end;
        %if %sysfunc(notdigit(%superq(cumulative_year))) %then %do;
            %put ERROR: RT_CUMULATIVE_YEAR must be a year.;
            %goto done;
        %end;
    %end;

    %let target_year = &valuation_year;
    %if %length(%superq(target_year)) = 0 %then %do;
        %if &has_cumulative %then %let target_year = %sysfunc(max(&source_year,&cumulative_year));
        %else %let target_year = %eval(&source_year + 1);
    %end;
    %else %if %sysfunc(notdigit(%superq(target_year))) %then %do;
        %put ERROR: RT_VALUATION_YEAR must be a year.;
        %goto done;
    %end;

    %if &has_cumulative %then %do;
        %if &cumulative_year <= &target_year %then %do;
            data work.&stage._paid_bal(keep=accident_year eval_year amount)
                 work.&stage._inc_bal(keep=accident_year eval_year amount);
                length year_text paid_year incurred_year $32;
                array columns[3] _temporary_ (&prior_paid &current_paid &cumulative_incurred);
                array amounts[3] _temporary_;
                dsid = open("&triangle","I");
                if dsid <= 0 then stop;

                rc = fetch(dsid);
                do while (rc = 0);
                    if vartype(dsid,&cumulative_ay) = 'C' then
                        year_text = strip(getvarc(dsid,&cumulative_ay));
                    else if not missing(getvarn(dsid,&cumulative_ay)) then
                        year_text = strip(put(getvarn(dsid,&cumulative_ay),best12.));
                    else year_text = '';

                    if missing(year_text) then do;
                        paid_year = strip(getvarc(dsid,&paid_ay));
                        incurred_year = strip(getvarc(dsid,&incurred_ay));
                        if paid_year = incurred_year then year_text = paid_year;
                    end;

                    if char(year_text,1) = '<' then accident_year = 0;
                    else accident_year = input(year_text, ?? best32.);

                    if not missing(accident_year) and accident_year <= &cumulative_year then do;
                        eval_year = &cumulative_year;
                        do slot = 1 to dim(columns);
                            if vartype(dsid,columns[slot]) = 'N' then
                                amounts[slot] = getvarn(dsid,columns[slot]);
                            else
                                amounts[slot] = input(compress(getvarc(dsid,columns[slot]),','), ?? best32.);
                        end;

                        /* (1) + (3); the new AY has no prior-year balance. */
                        if accident_year = &cumulative_year and missing(amounts[1]) then amounts[1] = 0;
                        if n(amounts[1],amounts[2]) = 2 then do;
                            amount = amounts[1] + amounts[2];
                            output work.&stage._paid_bal;
                        end;
                        /* Use the supplied cumulative incurred amount (5). */
                        if not missing(amounts[3]) then do;
                            amount = amounts[3];
                            output work.&stage._inc_bal;
                        end;
                    end;
                    rc = fetch(dsid);
                end;
                rc = close(dsid);
                stop;
            run;
            %if &syserr > 4 %then %goto done;
            %let paid_cumulative = work.&stage._paid_bal;
            %let incurred_cumulative = work.&stage._inc_bal;
        %end;
        %else %put NOTE: The cumulative claims year &cumulative_year follows the requested valuation year &target_year.;
    %end;

    %update_case_triangle(
        triangle=work.&stage._paid, out=work.&stage._paid_tri, ldf_out=work.&stage._paid_ldf,
        valuation_year=&target_year, ay_count=&ay_count, snapshot=&paid_snapshot,
        cumulative=&paid_cumulative, ldf_max_month=&ldf_max_month, selected=&selected, large=&large_long, large_kind=PAID
    );
    %update_case_triangle(
        triangle=work.&stage._incurred, out=work.&stage._inc_tri, ldf_out=work.&stage._inc_ldf,
        valuation_year=&target_year, ay_count=&ay_count, snapshot=&incurred_snapshot,
        cumulative=&incurred_cumulative, ldf_max_month=&ldf_max_month, selected=&selected, large=&large_long, large_kind=INCURRED
    );
    %if not %sysfunc(exist(work.&stage._paid_tri,DATA)) or
        not %sysfunc(exist(work.&stage._inc_tri,DATA)) or
        not %sysfunc(exist(work.&stage._paid_ldf,DATA)) or
        not %sysfunc(exist(work.&stage._inc_ldf,DATA)) %then %goto done;

    data &paid_out;
        set work.&stage._paid_tri;
    run;
    %if &syserr > 4 %then %goto done;

    data &incurred_out;
        set work.&stage._inc_tri;
    run;
    %if &syserr > 4 %then %goto done;

    data &paid_ldf_out;
        set work.&stage._paid_ldf;
    run;
    %if &syserr > 4 %then %goto done;

    data &incurred_ldf_out;
        set work.&stage._inc_ldf;
    run;

%done:
    proc datasets library=work nolist nowarn;
        delete &stage._layout &stage._paid &stage._incurred &stage._paid_bal
               &stage._inc_bal &stage._large &stage._paid_tri &stage._inc_tri
               &stage._paid_ldf &stage._inc_ldf / memtype=data;
    quit;
    options &old_varname;
%mend;

%run_reserve(
    triangle=&rt_input,
    paid_out=&rt_paid_tri,
    incurred_out=&rt_inc_tri,
    paid_ldf_out=&rt_paid_ldf,
    incurred_ldf_out=&rt_inc_ldf,
    valuation_year=&rt_valuation_year,
    ay_count=&rt_ay_count,
    snapshot=&rt_snapshot,
    paid_snapshot=&rt_paid_snapshot,
    incurred_snapshot=&rt_incurred_snapshot,
    cumulative_year=&rt_cumulative_year,
    ldf_max_month=&rt_ldf_max_month,
    selected=&rt_selected,
    large=&rt_large
);
