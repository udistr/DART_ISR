#!/bin/csh
#
# DART software - Copyright UCAR. This open source software is provided
# by UCAR, "as is", without charge, subject to all terms of use at
# http://www.image.ucar.edu/DAReS/DART/DART_download
#
# madis converter - reads in the madis netcdf hourly files of one type from
# the start to the end hour and writes them all to one DART obs_seq file,
# ./data_madis/obs_seq_<type>. get_obs.csh merges the types and keeps the
# observations of the assimilation window.
#
# this script requires the converter convert_madis_<type> and its
# input.nml in the current directory.


# set the following variable to true if you're planning to pass the 
# start & end times for this script in as command line args.  
# set it to false if you're planning to set the times by editing this file.

set command_line_args = true

# set the type, and first and last times.  can roll over day, month and 
# year boundaries.  hours go from 0 to 23; days 1 to 31; months 1 to 12.
# do not add a preceeding 0 to any single digit values.

if ($command_line_args == true) then
  if ($#argv != 9) then
     echo usage: $0 type start_year start_month start_day start_hour end_year end_month end_day end_hour
     exit 1
  endif
  set type        = $argv[1]

  set start_year  = $argv[2]
  set start_month = $argv[3]
  set start_day   = $argv[4]
  set start_hour  = $argv[5]
  
  set end_year    = $argv[6]
  set end_month   = $argv[7]
  set end_day     = $argv[8]
  set end_hour    = $argv[9]
else
  # set this to the specific type:  metar, mesonet, acars, marine, rawin
  set type=metar

  set start_year  = 2005
  set start_month = 8
  set start_day   = 26
  set start_hour  = 0
  
  set end_year    = 2005
  set end_month   = 8
  set end_day     = 26
  set end_hour    = 0
endif
# set this to true to make a single output file for each calendar day.
# set it to false to make one output file per input file.
set daily = true

# locations for input madis netcdf files, output dart obs_seq files.
# assumes directory structure under this location with the naming
# convention: .../YYYYMM/DD/${type}
set src_base_dir = /shared/DART/MADIS
# get_obs.csh writes copies of the MADIS files cut down to the domain to
# ./madis_subset (see subset_madis.py); they convert much faster
if ( -d madis_subset ) set src_base_dir = ${cwd}/madis_subset
#set HH = `printf %02d $start_hour`
#set DATE = `echo ${2}${3}${4}${HH} +3h | ./advance_time`
set out_dir = ./data_madis/ #/shared/DART/ISR/output/${DATE}/MADIS/

set obs_out = obs_seq.${type}

# end of things you should have to set in this script

# number of hours from the start to the end hour (inclusive), including
# rolling over day, month and year boundaries. GNU date (UTC) is used for
# the time arithmetic instead of DART's advance_time: every start of a
# program from the shared file system can take a minute or more when the
# head node is busy, and this loop needed two per hour.
set t_start = `date -u -d "${start_year}-${start_month}-${start_day} ${start_hour}:00 UTC" +%s`
set t_end   = `date -u -d "${end_year}-${end_month}-${end_day} ${end_hour}:00 UTC" +%s`
@ totalhrs = ( $t_end - $t_start ) / 3600 + 1
echo hours to process: $totalhrs
set t_cur = $t_start

# clean up before starting loop
rm -f $obs_out

# loop over each hour
set h=1
while ( $h <= $totalhrs )

  # the current hour as YYYYMMDDHH, and its parts
  set curhr=`date -u -d @${t_cur} +%Y%m%d%H`
  set  year=`echo $curhr | cut -b1-4`
  set month=`echo $curhr | cut -b5-6`
  set   day=`echo $curhr | cut -b7-8`
  set  hour=`echo $curhr | cut -b9-10`

  # status/debug - comment in or out as desired.
  echo starting processing for ${year} ${month} ${day} ${hour}

  ##################################################################

  # $year, $month, $day and $hour are available to be used as needed.

  ##################################################################

  # make sure output dir exists.  could make it per month, or per day
  # by adding year, month, day to dirname here.
  if (! -d $out_dir) mkdir -p $out_dir

  if ($type == "marine") then
      set type2 = "maritime"
  else if ($type == "rawin") then
      set type2 = "raob"
  else if ($type == "satwnd") then
      set type2 = "HDW1h"
  else
      set type2 = $type
  endif

  set point_list = (acars acarsProfiles HDW HDW1h maritime metar POES profiler radiometer raob sao satrad)

  # append YYYYMM/DD/type to the base directory
  if (`echo $point_list | grep -w $type2` != "") then
      set nc="netcdf"
      set src_dir = ${src_base_dir}/point/${type2}/${nc}/
  else
      set nc="netCDF"
      set src_dir = ${src_base_dir}/LDAD/${type2}/${nc}/
  endif

  # input and output filenames (without paths)
  set infn  = ${year}${month}${day}_${hour}00

  if (! -e $src_dir/$infn) then
    if ($type == "satwnd") then
      set src_dir = ${src_base_dir}/point/HDW/${nc}/
    endif
  endif

  if ($daily == true) then
    set outfn = obs_seq_${type}
  else
    set outfn = obs_seq_${type}
  endif

  # if the input is still zipped, unzip it
  if ( -f $src_dir/${infn}.gz ) gunzip $src_dir/${infn}.gz

  # set these to T or F as you wish:
  # the rawinsonde converter reads two logicals from standard input to
  # control whether to ouput significant level winds and/or significant
  # level temperatures in addition to the mandatory level info.
  # the satwind converter reads three logicals to control whether to
  # output IR, VIS, and/or WV band winds.
  # the other converters read nothing from stdin.
  if ( $type == "rawin") then
    set instring = 'T T'
  else if ( $type == "satwnd" ) then
    set instring = 'T T T'
  else
    set instring = ''
  endif

  if ( -f $src_dir/$infn ) then
    ln -sf $src_dir/$infn  ${type}_input.nc
    echo $instring | ./convert_madis_${type} >&! out.convert_madis_${type}
  else
    echo input filename $src_dir/$infn not found, hour skipped
  endif

  # The converters append to an existing $obs_out, so all hours of the window
  # accumulate in one file, which is moved after the loop. (Moving it at hour
  # 23, as before, made windows that cross midnight lose the hours before
  # midnight, because the file was overwritten by the after-midnight part.)

  ##################################################################

  # advance the hour and the loop counter
  @ t_cur += 3600
  @ h += 1
 
end

# finish up any partial days and clean up
if ( -f $obs_out) mv $obs_out $out_dir/$outfn

rm -f ${type}_input.nc

exit 0


