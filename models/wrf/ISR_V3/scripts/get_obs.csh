#!/bin/csh
#
# DART software - Copyright UCAR. This open source software is provided
# by UCAR, "as is", without charge, subject to all terms of use at
# http://www.image.ucar.edu/DAReS/DART/DART_download
#
# get_obs.csh - collect the observations for one analysis time
#
#    usage: get_obs.csh YYYYMMDDHH param.csh
#
# Converts the MADIS and IMS observations around the analysis time DATE to
# DART format and merges them into ${OUTPUT_DIR}/${DATE}/obs_seq.out.
# A copy is kept in ${OUTPUT_DIR}/OBS and reused if the script runs again
# (delete it if you change the observation processing).
#
# filter assimilates the observations in (DATE - ASSIM_INT/2, DATE + ASSIM_INT/2].
#  - MADIS hourly files cover about one hour (METAR: HH-15min..HH+45min,
#    mesonet: HH:00..HH:59), so every hour that touches the window is
#    converted, and obs_sequence_tool keeps the observations inside the window
#    (filter stops if obs_seq.out has observations before its window).
#  - IMS files are snapshots at full hours; the full hours inside the window
#    are used.

set DATE      = ${1}
set paramfile = `readlink -f ${2}`
source $paramfile

cd ${OBSPROC_DIR}
mkdir -p data_ims data_madis ${OUTPUT_DIR}/OBS ${OUTPUT_DIR}/${DATE}

cp ${SHELL_SCRIPTS_DIR}/get_madis.csh .
cp ${SHELL_SCRIPTS_DIR}/convert_madis.csh .
cp ${SHELL_SCRIPTS_DIR}/madis_conv.csh .
cp ${SHELL_SCRIPTS_DIR}/subset_madis.py .
cp ${TEMPLATE_DIR}/input.nml.template input.nml

if ( -e ${OUTPUT_DIR}/OBS/obs_seq.out_${DATE} ) then
  echo "obs_seq.out for ${DATE} found in ${OUTPUT_DIR}/OBS, reusing it"
  cp ${OUTPUT_DIR}/OBS/obs_seq.out_${DATE} ${OUTPUT_DIR}/${DATE}/obs_seq.out
  exit 0
endif

echo "collecting observations for ${DATE}"

set YY1 = `echo $DATE | cut -c1-4`
set MM1 = `echo $DATE | cut -c5-6`
set DD1 = `echo $DATE | cut -c7-8`
set HH1 = `echo $DATE | cut -c9-10`

# window (in seconds since 1970, UTC)
@ half_min  = ( ${ASSIM_INT_HOURS} * 60 + ${ASSIM_INT_MINUTES} ) / 2
set t_anal  = `date -u -d "${YY1}${MM1}${DD1} ${HH1}:00 UTC" "+%s"`
@ win_start = $t_anal - $half_min * 60
@ win_end   = $t_anal + $half_min * 60

########################################################################
# MADIS data: all hours that touch the window
########################################################################

@ madis_start = $win_start - ( $win_start % 3600 )
@ madis_end   = $win_end   - ( $win_end   % 3600 )

# MADIS is downloaded per day; make sure every day of the window is there
set day_start = `date -u -d @${madis_start} "+%Y%m%d"`
set day_end   = `date -u -d @${madis_end}   "+%Y%m%d"`
./get_madis.csh ${day_start}00 $paramfile
if ( ${day_end} != ${day_start} ) ./get_madis.csh ${day_end}00 $paramfile

set MADIS_START = `date -u -d @${madis_start} "+%Y %-m %-d %-H"`
set MADIS_END   = `date -u -d @${madis_end}   "+%Y %-m %-d %-H"`

# remove files of a previous date so they cannot be merged by mistake
set nonomatch
${REMOVE} data_madis/obs_seq_* data_ims/* madis_subset madis_subset.part
unset nonomatch

# The MADIS files are global. Keep only the reports near the domain, which
# makes the conversion much faster and gives the same observations inside the
# obs_sequence_tool box (madis_conv.csh reads ./madis_subset if it exists,
# otherwise the full files).
set hours = ()
set t = $madis_start
while ( $t <= $madis_end )
  set hours = ( $hours `date -u -d @$t "+%Y%m%d_%H00"` )
  @ t += 3600
end
python -I subset_madis.py input.nml ${MADIS_DATA} madis_subset $hours >&! log.subset_madis
if ( $status != 0 ) then
  echo "WARNING: subset_madis.py failed (see ${OBSPROC_DIR}/log.subset_madis); converting the full MADIS files"
  ${REMOVE} madis_subset madis_subset.part
endif

echo "converting MADIS data from ${MADIS_START} to ${MADIS_END} (Y M D H)"
./convert_madis.csh ${MADIS_START} ${MADIS_END}

########################################################################
# IMS data: full hours inside the window (start excluded, end included)
########################################################################

@ ims_start = $win_start - ( $win_start % 3600 ) + 3600
@ ims_end   = $win_end   - ( $win_end   % 3600 )

source /shared/miniconda3/etc/profile.d/conda.csh
conda activate xmitgcm

set current = $ims_start
while ( $current <= $ims_end )
  set YMDH = `date -u -d @$current "+%Y%m%d%H"`
  if ( -e ${IMS_DATA}/data/ims_${YMDH}.txt ) then
    echo "IMS data for ${YMDH} found in archive"
    cp ${IMS_DATA}/data/ims_${YMDH}.txt data_ims/
  else
    set YEAR  = `echo $YMDH | cut -c1-4`
    set MONTH = `echo $YMDH | cut -c5-6`
    set DAY   = `echo $YMDH | cut -c7-8`
    set HOUR  = `echo $YMDH | cut -c9-10`
    echo "downloading IMS data for ${YMDH}"
    ipython get_ims.py $YEAR $MONTH $DAY $HOUR
    if ( -e data_ims/ims_${YMDH}.txt ) then
      cp data_ims/ims_${YMDH}.txt ${IMS_DATA}/data/
    else
      echo "WARNING: no IMS data for ${YMDH}"
    endif
  endif
  @ current += 3600
end

conda deactivate

set nonomatch
set ims_files = ( data_ims/ims_*.txt )
unset nonomatch

if ( -e "$ims_files[1]" ) then
  cat data_ims/ims_*.txt >! data_ims/obs_seq_ims.txt
  ./text_to_obs >&! log.text_to_obs
  if ( `grep -c "Finished" log.text_to_obs` == 0 ) then
    echo "ERROR: text_to_obs failed; see ${OBSPROC_DIR}/log.text_to_obs"
    exit 1
  endif
  grep "text_to_obs read" log.text_to_obs
else
  echo "WARNING: no IMS observations for ${DATE}"
endif

########################################################################
# merge everything that was produced
########################################################################

${REMOVE} obs_files.txt obs_seq.out
touch obs_files.txt
foreach f ( data_madis/obs_seq_acars   data_madis/obs_seq_marine  data_madis/obs_seq_mesonet \
            data_madis/obs_seq_metar   data_madis/obs_seq_profiler data_madis/obs_seq_rawin \
            data_madis/obs_seq_satwnd  data_ims/obs_seq_ims )
  if ( -e $f ) echo $f >> obs_files.txt
end

if ( -z obs_files.txt ) then
  echo "ERROR: no observations were converted for ${DATE}"
  exit 1
endif
echo "merging:" `cat obs_files.txt`

# keep only filter's window (DATE - half, DATE + half]; the converted hours
# reach beyond it. first_obs/last_obs are inclusive, so start 1 s after
# DATE - half (an observation exactly then belongs to the previous cycle)
set first_obs = (`echo ${DATE} -${half_min}m -g | ./advance_time`)
set last_obs  = (`echo ${DATE}  ${half_min}m -g | ./advance_time`)
@ first_obs[2] += 1
sed -i "/&obs_sequence_tool_nml/a\   first_obs_days     = ${first_obs[1]},\n   first_obs_seconds  = ${first_obs[2]},\n   last_obs_days      = ${last_obs[1]},\n   last_obs_seconds   = ${last_obs[2]}," input.nml

${DART_DIR}/models/wrf/work/obs_sequence_tool >&! log.obs_sequence_tool
if ( ! -e obs_seq.out ) then
  echo "ERROR: obs_sequence_tool failed; see ${OBSPROC_DIR}/log.obs_sequence_tool"
  exit 1
endif

cp obs_seq.out ${OUTPUT_DIR}/OBS/obs_seq.out_${DATE}
mv obs_seq.out ${OUTPUT_DIR}/${DATE}/

exit 0
