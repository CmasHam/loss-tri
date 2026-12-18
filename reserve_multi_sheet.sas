/* Close Excel before running. */
%let excel=C:\Data\reserve.xlsx;
%let valuation_year=;
%let selected=MEAN;
options validvarname=any validmemname=extend;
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


%macro one_sheet;
proc import datafile="&excel" out=work._ms_raw dbms=xlsx replace;
 sheet="&&sheet&i"; getnames=no;
run;
%if &syserr>4 %then %return;
%local cy sy ages;
%let cy=;
%let sy=;
%let ages=;
data work._ms_cells;
 length cell $512;
 dsid=open('work._ms_raw','I');
 row=0;
 do while(fetch(dsid)=0);
  row+1;
  do col=1 to attrn(dsid,'NVARS');
   if vartype(dsid,col)='C' then cell=strip(getvarc(dsid,col));
   else cell=strip(put(getvarn(dsid,col),best32.));
   if cell not in ('','.') then output;
  end;
 end;
 rc=close(dsid);
 keep row col cell;
 stop;
run;
proc sql;
 create table work._ms_heads as
 select row,col,upcase(cell) as kind
 from work._ms_cells
 where upcase(cell) in ('NET CLAIMS PAID','NET CLAIMS INCURRED','累積自留已發生賠款','自留已付','自留未付');
 create table work._ms_hdr as
 select h.kind,h.row as title_row,h.col as start_col,c.col,
 input(scan(c.cell,1,' '),?? best32.) as dev
 from work._ms_heads h inner join work._ms_cells c
 on c.row=h.row+1 and c.col>h.col
 where h.kind in ('NET CLAIMS PAID','NET CLAIMS INCURRED','自留已付','自留未付')
 and prxmatch('/^[0-9]+\s+months?$/i',strip(c.cell))
 and not exists(select * from work._ms_cells z where z.row=c.row and z.col>h.col and z.col<c.col
 and not prxmatch('/^[0-9]+\s+months?$/i',strip(z.cell)))
 and c.col-h.col=calculated dev/12;
 create table work._ms_long as
 select h.kind,h.dev,a.cell as ay length=256,
 input(compress(b.cell,','),?? best32.) as amount
 from work._ms_hdr h inner join work._ms_cells a
 on a.col=h.start_col and a.row>h.title_row+1
 left join work._ms_cells b on b.row=a.row and b.col=h.col
 where ((h.kind in ('NET CLAIMS PAID','NET CLAIMS INCURRED') and prxmatch('/^<?[12][0-9]{3}$/',strip(a.cell)))
 or (h.kind in ('自留已付','自留未付') and prxmatch('/[12][0-9]{3}\s*AY/i',a.cell)))
 and not exists(select * from work._ms_heads z where z.col=h.start_col and z.row>h.title_row and z.row<=a.row);
 create table work._ms_bal as
 select a.cell as ay length=32, 
 input(compress(p.cell,','),?? best32.) as prior,
 input(compress(q.cell,','),?? best32.) as current,
 input(compress(t.cell,','),?? best32.) as incurred
 from work._ms_heads h inner join work._ms_cells a
 on a.col=h.col and a.row>h.row+1
 left join work._ms_cells p on p.row=a.row and p.col=h.col+1
 left join work._ms_cells q on q.row=a.row and q.col=h.col+3
 left join work._ms_cells t on t.row=a.row and t.col=h.col+5
 where h.kind='累積自留已發生賠款' and h.row=(select min(row) from work._ms_heads where kind='累積自留已發生賠款')
 and prxmatch('/^<?[12][0-9]{3}$/',strip(a.cell))
 and not exists(select * from work._ms_heads z where z.col=h.col and z.row>h.row and z.row<=a.row);
quit;
proc sql noprint outobs=1;
 select substr(c.cell,prxmatch('/[12][0-9]{3}/',c.cell),4) into :cy trimmed
 from work._ms_heads h inner join work._ms_cells c on c.row=h.row+1 and c.col=h.col+3
 where h.kind='累積自留已發生賠款' and prxmatch('/[12][0-9]{3}/',c.cell)
 order by h.row;
quit;
proc sql noprint;
 select max(input(ay,?? best32.)),count(distinct case when substr(ay,1,1) ne '<' then ay end)
 into :sy trimmed,:ages trimmed from work._ms_long where kind='NET CLAIMS PAID';
quit;
%if %length(&cy)=0 or %length(&sy)=0 or &sy=. %then %do;
 %put ERROR: Missing triangle or cumulative year in &&sheet&i;
 %return;
%end;
%local target;
%let target=&valuation_year;
%if %length(&target)=0 %then %let target=%sysfunc(max(&sy,&cy));
data work._ms_pb(keep=accident_year eval_year amount) work._ms_ib(keep=accident_year eval_year amount);
 set work._ms_bal;
 if substr(ay,1,1)='<' then accident_year=0;
 else accident_year=input(ay,4.);
 eval_year=&cy;
 if accident_year=&cy and missing(prior) then prior=0;
 if n(prior,current)=2 then do; amount=prior+current; output work._ms_pb; end;
 if not missing(incurred) then do; amount=incurred; output work._ms_ib; end;
run;
proc sort data=work._ms_long; by kind ay dev; run;
proc transpose data=work._ms_long(where=(kind='NET CLAIMS PAID')) out=work._ms_p(drop=_name_) prefix=dev;
 by ay; id dev; var amount;
run;
proc transpose data=work._ms_long(where=(kind='NET CLAIMS INCURRED')) out=work._ms_i(drop=_name_) prefix=dev;
 by ay; id dev; var amount;
run;
proc sql;
 create table work._ms_l0 as
 select ay,dev, sum(case when kind='自留已付' then amount else . end) as delta,
 sum(case when kind='自留未付' then amount else . end) as balance
 from work._ms_long where kind in ('自留已付','自留未付') group by ay,dev order by ay,dev;
quit;
data work._ms_l;
 set work._ms_l0;
 by ay;
 retain paid outstanding;
 if first.ay then do; paid=0; outstanding=0; end;
 paid=sum(paid,delta);
 if not missing(balance) then outstanding=balance;
 incurred=paid+outstanding;
 accident_year=input(substr(ay,prxmatch('/[12][0-9]{3}\s*AY/i',ay),4),4.);
 dev_month=dev;
 output;
 if last.ay then do dev_month=dev+12 to 12*(&ages+1) by 12; output; end;
 keep accident_year dev_month paid incurred;
run;
%update_case_triangle(triangle=work._ms_p,out=work._ms_pt,ldf_out=work._ms_pl,valuation_year=&target,ay_count=&ages,cumulative=work._ms_pb,selected=&selected,large=work._ms_l,large_kind=PAID);
%update_case_triangle(triangle=work._ms_i,out=work._ms_it,ldf_out=work._ms_il,valuation_year=&target,ay_count=&ages,cumulative=work._ms_ib,selected=&selected,large=work._ms_l,large_kind=INCURRED);
%if %sysfunc(exist(work._ms_pt)) and %sysfunc(exist(work._ms_it)) and %sysfunc(exist(work._ms_pl)) and %sysfunc(exist(work._ms_il)) %then %do;
 %local j dest src;
 %do j=1 %to 4;
  %let dest=%scan(PAID_TRI INC_TRI PAID_LDF INC_LDF,&j);
  %let src=%scan(pt it pl il,&j);
  data work._ms_&src;
   length accounting_line $128;
   set work._ms_&src;
   accounting_line=symget("sheet&i");
  run;
  %if %sysfunc(exist(work.&dest)) %then %do;
   data work.&dest; set work.&dest work._ms_&src; run;
  %end;
  %else %do;
   data work.&dest; set work._ms_&src; run;
  %end;
 %end;
%end;
%mend;
%macro all_sheets;
libname src xlsx "&excel" access=readonly;
proc sql noprint;
 select count(*) into :ns trimmed from dictionary.tables where libname='SRC' and memtype='DATA';
 select memname into :sheet1-:sheet9999 from dictionary.tables where libname='SRC' and memtype='DATA';
quit;
libname src clear;
proc datasets library=work nolist nowarn;
 delete PAID_TRI INC_TRI PAID_LDF INC_LDF;
quit;
%do i=1 %to &ns;
 %one_sheet;
 proc datasets library=work nolist nowarn;
 delete _ms_:;
 quit;
%end;
%mend;
%all_sheets;
