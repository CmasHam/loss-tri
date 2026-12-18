/* Set the Excel path without quotation marks. */
%let excel = C:\Data\reserve.xlsx;

options validvarname=any validmemname=extend;

proc import datafile="&excel"
    out=work.test
    dbms=xlsx replace;
    sheet="2";
    getnames=yes;
run;

proc contents data=work.test;
run;

proc print data=work.test(obs=5);
run;
