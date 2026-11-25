#!/bin/csh
#
# archive_s3.csh - upload finished cycles to S3 and free local disk space
#
#   usage: archive_s3.csh param.csh YYYYMMDDHH [YYYYMMDDHH ...]
#
# For every date given:
#   1. if the cycle has an analysis (obs_seq.final), wait until its background
#      diagnostics are finished (obs_diags_done from diagnostics_obs.csh; at
#      most 1 hour),
#   2. upload ${OUTPUT_DIR}/<date> to ${S3_PREFIX}/<experiment>/output/<date>/
#      with 'aws s3 sync',
#   3. verify the upload (a dry-run sync must find nothing left to upload) and
#      write the marker file ${OUTPUT_DIR}/<date>/ARCHIVED_S3.
# The experiment's scripts and templates are uploaded too (provenance).
#
# Then, if S3_KEEP_LOCAL > 0, local cycle folders more than S3_KEEP_LOCAL-1
# cycles older than the newest date given are deleted -- only if they carry the
# ARCHIVED_S3 marker. Newer folders (e.g. prepared observations) are never
# touched. A failed upload is retried the next time the cycle is passed in.
#
# driver.csh runs this in the background after every cycle. It can also be run
# by hand, e.g. to archive the initial-conditions folder or any leftovers.
# <experiment> is the name of the experiment directory (basename of BASE_DIR).

if ( $#argv < 2 ) then
   echo "usage: $0 param.csh YYYYMMDDHH [YYYYMMDDHH ...]"
   exit 1
endif

set paramfile = `readlink -f $1`
source $paramfile
shift

if ( ! $?S3_ARCHIVE ) then
   echo "S3_ARCHIVE is not set in ${paramfile}; nothing to do"
   exit 0
endif
if ( $S3_ARCHIVE != 1 ) exit 0

set exp_name   = `basename ${BASE_DIR}`
set s3_exp     = ${S3_PREFIX}/${exp_name}
set exit_code  = 0
set newest     = 0

echo "archive_s3.csh started `date` for: $argv"

# provenance: scripts and templates of this experiment
aws s3 sync --only-show-errors ${SHELL_SCRIPTS_DIR} ${s3_exp}/scripts
aws s3 sync --only-show-errors ${TEMPLATE_DIR}      ${s3_exp}/template

foreach datea ( $argv )

   if ( $datea > $newest ) set newest = $datea

   set src  = ${OUTPUT_DIR}/${datea}
   set dest = ${s3_exp}/output/${datea}

   if ( ! -d $src ) then
      echo "${src} does not exist, skipping"
      continue
   endif
   if ( -e ${src}/ARCHIVED_S3 ) then
      echo "${datea} is already archived"
      continue
   endif

   # analysis cycles get diagnostics in the background; wait for them
   if ( -e ${src}/obs_seq.final ) then
      set n = 0
      while ( ! -e ${src}/obs_diags_done && $n < 360 )
         sleep 10
         @ n++
      end
      if ( ! -e ${src}/obs_diags_done ) then
         echo "WARNING: diagnostics of ${datea} not finished after 1 hour; archiving anyway"
      endif
   endif

   echo "uploading ${src} -> ${dest}   (`date`)"
   aws s3 sync --only-show-errors ${src} ${dest}
   set rc = $status
   set left = `aws s3 sync --dryrun ${src} ${dest} |& grep -c "upload"`

   if ( $rc == 0 && $left == 0 ) then
      set nfiles = `find -L ${src} -type f | wc -l`
      set nbytes = `find -L ${src} -type f -printf '%s\n' | awk '{s+=$1} END {printf "%.0f", s}'`
      echo "verified ${datea}: ${nfiles} files, ${nbytes} bytes in ${dest}"
      echo "${dest}  `date`" >! ${src}/ARCHIVED_S3
   else
      echo "ERROR: upload of ${datea} failed or is incomplete (aws status ${rc}, ${left} files left);"
      echo "       it is retried the next time this date is passed to archive_s3.csh"
      set exit_code = 1
   endif

end

# free local disk: delete archived cycles older than the newest S3_KEEP_LOCAL
if ( $?S3_KEEP_LOCAL ) then
   if ( $S3_KEEP_LOCAL > 0 && $newest > 0 ) then
      @ back_hours = ( $S3_KEEP_LOCAL - 1 ) * $ASSIM_INT_HOURS
      set ny = `echo $newest | cut -c1-8`
      set nh = `echo $newest | cut -c9-10`
      set cutoff = `date -u -d "${ny} ${nh}:00 UTC - ${back_hours} hours" "+%Y%m%d%H"`
      foreach c ( `ls -1 ${OUTPUT_DIR} | grep -E '^[0-9]{10}$'` )
         if ( $c < $cutoff && -e ${OUTPUT_DIR}/${c}/ARCHIVED_S3 ) then
            echo "deleting local copy of archived cycle ${c}"
            ${REMOVE} ${OUTPUT_DIR}/${c}
         endif
      end
   endif
endif

echo "archive_s3.csh finished `date`"
exit $exit_code
