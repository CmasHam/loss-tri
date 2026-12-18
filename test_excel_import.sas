/* Set the Excel path without quotation marks. */
%let excel = C:\Data\reserve.xlsx;

options validvarname=any validmemname=extend;

%put NOTE: Excel file exists = %sysfunc(fileexist(%superq(excel)));

libname src xlsx "&excel" access=readonly;

proc contents data=src._all_ nods;
run;

proc copy in=src out=work;
run;

proc contents data=work._all_ nods;
run;

libname src clear;
