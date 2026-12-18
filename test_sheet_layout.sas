/* Close Excel before running. */
%let excel = C:\Data\reserve.xlsx;
options validvarname=any validmemname=extend;

libname src xlsx "&excel" access=readonly;
proc sql noprint;
    select count(*) into :ns trimmed
    from dictionary.tables where libname='SRC' and memtype='DATA';
    select memname into :sheet1-:sheet9999
    from dictionary.tables where libname='SRC' and memtype='DATA';
quit;
libname src clear;

%macro scan_sheets;
%do i=1 %to &ns;
    proc import datafile="&excel" out=work._sheet dbms=xlsx replace;
        sheet="&&sheet&i";
        getnames=no;
    run;
    %if &syserr <= 4 %then %do;
        data _null_;
            length cell $512 sheet $128 kind $40;
            sheet=symget("sheet&i");
            dsid=open('work._sheet','I');
            if dsid<=0 then stop;
            row=0;
            do while(fetch(dsid)=0);
                row+1;
                do col=1 to attrn(dsid,'NVARS');
                    if vartype(dsid,col)='C' then cell=strip(getvarc(dsid,col));
                    else cell=strip(put(getvarn(dsid,col),best32.));
                    kind='';
                    select(upcase(cell));
                        when('NET CLAIMS PAID') kind='PAID';
                        when('NET CLAIMS INCURRED') kind='INCURRED';
                        when('累積自留已發生賠款') kind='CUMULATIVE';
                        when('自留已付') kind='LARGE PAID';
                        when('自留未付') kind='LARGE OUTSTANDING';
                        when('ACCIDENT YEAR') kind='AY HEADER';
                        otherwise;
                    end;
                    if not missing(kind) then put sheet= row= col= kind=;
                end;
            end;
            rc=close(dsid);
            stop;
        run;
    %end;
    proc datasets library=work nolist nowarn;
        delete _sheet;
    quit;
%end;
%mend;
%scan_sheets;
