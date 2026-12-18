/* Close Excel before running. Set path without quotation marks. */
%let excel = C:\Data\reserve.xlsx;

options validvarname=any validmemname=extend;

libname src xlsx "&excel" access=readonly;

proc contents data=src._all_ nods;
run;

proc copy in=src out=work memtype=data;
run;

libname src clear;

proc contents data=work._all_ nods;
run;
