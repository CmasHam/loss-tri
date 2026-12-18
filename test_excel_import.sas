/* Change to an Excel path accessible from the SAS server. */
%let excel = C:\Data\reserve.xlsx;

options validvarname=any validmemname=extend;

libname src xlsx "&excel" access=readonly;

%macro test_import;
    %if %sysfunc(libref(src)) ne 0 %then %return;

    /* List worksheets before importing. */
    proc datasets library=src memtype=data;
    quit;

    /* Import each worksheet as a separate WORK data set. */
    proc copy in=src out=work memtype=data;
    run;

    libname src clear;
%mend;

%test_import;
