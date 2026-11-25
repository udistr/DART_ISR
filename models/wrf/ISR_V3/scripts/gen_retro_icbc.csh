#!/bin/csh
#
# DART software - Copyright UCAR. This open source software is provided
# by UCAR, "as is", without charge, subject to all terms of use at
# http://www.image.ucar.edu/DAReS/DART/DART_download

#==================================================================
#BSUB -J gen_retro_icbc
#BSUB -o gen_retro_icbc.%J.log
#BSUB -P 25000077 # if using LSF, change this
#BSUB -W 0:38
#BSUB -q regular
#BSUB -n 64
#BSUB -x
#BSUB -R "span[ptile=64]"

#PBS -N gen_retro_icbc
#PBS -A 25000077 # if using PBS, change this
#PBS -l walltime=00:38
#PBS -q regular               
#PBS -o gen_retro_icbc.out                    
#PBS -j oe                              
#PBS -k eod                              
#PBS -l select=5:ncpus=60:mpiprocs=60
#PBS -V                        

echo "gen_retro_icbc.csh is running in `pwd`"

########################################################################
#
#   gen_retro_icbc.csh - shell script that generates the
#                                     necessary wrfinput_d01 and
#                                     wrfbdy_d01 files for running
#                                     a real-time analysis system.
#
#     created May 2009, Ryan Torn, U. Albany
#
# This creates   output/${date}/wrfbdy_d01_{days}_{seconds}_mean
#                output/${date}/wrfinput_d01_{days}_{time_step1}_mean
#                output/${date}/wrfinput_d01_{days}_{time_step2}_mean
########################################################################

if ( $#argv > 0 ) then
  set datea   = ${1} # starting date
  set datefnl   = ${2}
  set paramfile   = `readlink -f ${3}`
else
  set datea     = 2017042700
  set datefnl   = 2017042706 # set this appropriately #%%%#
  set paramfile = `readlink -f param.csh`
endif

source $paramfile

# The geo_*.nc files should already be in the ${ICBC_DIR}/*/ directories.
# ${LINK} ${GEO_FILES_DIR}/geo_*.nc .

mkdir -p ${ICBC_DIR}/metgrid
${LINK} ${WPS_SRC_DIR}/metgrid/METGRID.TBL ${ICBC_DIR}/metgrid/METGRID.TBL

while ( 1 == 1 )
   echo "Entering gen_retro_icbc.csh for $datea"

   if ( ! -d ${OUTPUT_DIR}/${datea} )  mkdir -p ${OUTPUT_DIR}/${datea}
   mkdir -p ${OUTPUT_DIR}/${datea}/logs

   cd ${ICBC_DIR}
   echo "entering working folder ${ICBC_DIR}"
   ${LINK} ${RUN_DIR}/input.nml input.nml
   #${REMOVE} gfs*pgrb2* *grib2

   #  prepare to run WPS ungrib and metgrid
   set start_date = `echo $datea 0 -w | ${DART_DIR}/models/wrf/work/advance_time`
   set end_date   = `echo $datea ${ASSIM_INT_HOURS} -w | ${DART_DIR}/models/wrf/work/advance_time`
   echo $start_date

   ${REMOVE} script.sed
   ${REMOVE} namelist.wps
   cat >! script.sed << EOF
 /start_date/c\
 start_date = 2*'${start_date}',
 /end_date/c\
 end_date   = 2*'${end_date}',
EOF

   set DD1 = `echo $datea | cut -c1-8`
   set HH1 = `echo $datea | cut -c9-10`
   set DD2 = `echo $datefnl | cut -c1-8`
   set HH2 = `echo $datefnl | cut -c9-10`
   cp  ${SHELL_SCRIPTS_DIR}/GetERA5-* ${SHELL_SCRIPTS_DIR}/Download_WRF_snap.csh .
   echo "Downloading ERA5 data"
   ./Download_WRF_snap.csh $DD1 $HH1 $DD2 $HH2 ${paramfile} >& output.download_era5
   echo "Finished downloading ERA5 data"

   cp ${WPS_SRC_DIR}/link_grib.csh .
   ./link_grib.csh ${ICBC_DIR}/${datea}/ERA5-*

   sed -f script.sed ${TEMPLATE_DIR}/namelist.wps.template >! namelist.wps
   
   ${LINK} ${WPS_SRC_DIR}/ungrib/Variable_Tables/Vtable.${GRIB_SRC} Vtable

   # The domain does not change, so geogrid only runs once per experiment.
   # (Delete ${ICBC_DIR}/geo_em.d01.nc if you change the domain.)
   if ( ! -e ${ICBC_DIR}/geo_em.d01.nc ) then
      echo "run geogrid in `pwd`"
      mkdir -p ${ICBC_DIR}/geogrid
      ${LINK} ${WPS_SRC_DIR}/geogrid/GEOGRID.TBL ${ICBC_DIR}/geogrid/GEOGRID.TBL
      ${WPS_SRC_DIR}/geogrid.exe >& output.geogrid.exe
      if ( ! -e ${ICBC_DIR}/geo_em.d01.nc ) then
         echo "ERROR: geogrid.exe failed; see ${ICBC_DIR}/output.geogrid.exe"
         exit 1
      endif
   endif

   # intermediate (FILE:*) and met_em files of earlier windows are not needed
   # again; without this they pile up in ${ICBC_DIR} (~1 GB per cycle)
   set nonomatch
   ${REMOVE} FILE:* met_em.d01.*
   unset nonomatch

   ${REMOVE}                    output.ungrib.exe.${GRIB_SRC}
   echo "runing ungrib"
   ${WPS_SRC_DIR}/ungrib.exe >& output.ungrib.exe.${GRIB_SRC}

   ${REMOVE}                     output.metgrid.exe
   echo "runing metgrid"
   ${WPS_SRC_DIR}/metgrid.exe >& output.metgrid.exe

   #${LINK} ${WPS_SRC_DIR}/met_em.d01.* .

   set datef  =  `echo $datea $ASSIM_INT_HOURS | ${DART_DIR}/models/wrf/work/advance_time`
   set gdatef = (`echo $datef 0 -g             | ${DART_DIR}/models/wrf/work/advance_time`)
   set hh     =  `echo $datea | cut -b9-10`

   #  Run real.exe twice, once to get first time wrfinput_d0? and wrfbdy_d01,
   #  then again to get second time wrfinput_d0? file
   set n = 1
   while ( $n <= 2 )

      echo "RUNNING REAL, STEP $n"
      echo " "

      if ( $n == 1 ) then
         set date1      = $datea
         set date2      = $datef
         set fcst_hours = $ASSIM_INT_HOURS
      else
         set date1      = $datef
         set date2      = $datef
         set fcst_hours = 0
      endif

      set yyyy1 = `echo $date1 | cut -c 1-4`
      set mm1   = `echo $date1 | cut -c 5-6`
      set dd1   = `echo $date1 | cut -c 7-8`
      set hh1   = `echo $date1 | cut -c 9-10`
      set yyyy2 = `echo $date2 | cut -c 1-4`
      set mm2   = `echo $date2 | cut -c 5-6`
      set dd2   = `echo $date2 | cut -c 7-8`
      set hh2   = `echo $date2 | cut -c 9-10`

      ${REMOVE} namelist.input script.sed
      cat >! script.sed << EOF
    /run_hours/c\
    run_hours                  = ${fcst_hours},
    /run_minutes/c\
    run_minutes                = 0,
    /run_seconds/c\
    run_seconds                = 0,
    /start_year/c\
    start_year                 = ${yyyy1}, ${yyyy1},
    /start_month/c\
    start_month                = ${mm1}, ${mm1},
    /start_day/c\
    start_day                  = ${dd1}, ${dd1},
    /start_hour/c\
    start_hour                 = ${hh1}, ${hh1},
    /start_minute/c\
    start_minute               = 00, 00,
    /start_second/c\
    start_second               = 00, 00,
    /end_year/c\
    end_year                   = ${yyyy2}, ${yyyy2},
    /end_month/c\
    end_month                  = ${mm2}, ${mm2},
    /end_day/c\
    end_day                    = ${dd2}, ${dd2},
    /end_hour/c\
    end_hour                   = ${hh2}, ${hh2},
    /end_minute/c\
    end_minute                 = 00, 00,
    /end_second/c\
    end_second                 = 00, 00,
EOF

      sed -f script.sed ${TEMPLATE_DIR}/namelist.input.meso >! namelist.input
     #${REMOVE} out.real.exe
     #${RUN_DIR}/WRF_RUN/real.serial.exe >& out.real.exe
     #if ( -e rsl.out.0000 )  cat rsl.out.0000 >> out.real.exe
     # real_done
      rm script.sed
      # remove old rsl files. ('if ( -f rsl.* )' aborted the whole script when
      # no rsl file existed yet; nonomatch makes an unmatched pattern harmless.)
      set nonomatch
      ${REMOVE} rsl.out.* rsl.error.*
      unset nonomatch
      @ cpus_per_task = ${FILTER_PROCS} / ${FILTER_MPI}
      echo "2i\"                                                                          >! script.sed
      echo "#=================================================================\"          >> script.sed
      echo "#SBATCH --partition=compute\"                                                 >> script.sed
      echo "#SBATCH --get-user-env\"                                                      >> script.sed
      echo "#SBATCH --export=ALL\"                                                        >> script.sed
      echo "#SBATCH -J output.real_${datea}\"                                             >> script.sed
      echo "#SBATCH --output=output.real.%j.out\"                                         >> script.sed
      echo "#SBATCH --error=output.real.%j.err\"                                          >> script.sed
      echo "#SBATCH --nodes=${FILTER_NODES}\"                                             >> script.sed
      echo "#SBATCH --ntasks-per-node=${FILTER_MPI}\"                                     >> script.sed
      echo "#SBATCH --cpus-per-task=${cpus_per_task}\"                                    >> script.sed
      echo "#=================================================================\"          >> script.sed
      echo "\"                                                                            >> script.sed
      echo ""                                                                             >> script.sed
      echo 's%${1}%'"${paramfile}%g"                                                      >> script.sed
      sed -f script.sed ${SHELL_SCRIPTS_DIR}/real.csh  >! real.csh

      sbatch  --wait real.csh && echo "Finished real"

      # need to look for something to know when this job is done
      # while ( ! -e ${ICBC_DIR}/real_done )
      #     sleep 15
      # end

      cat rsl.out.0000 >> output.real_${n}.exe
      if ( `cat rsl.out.0000 | grep -c "SUCCESS COMPLETE REAL_EM"` == 0 ) then
         echo "ERROR: real.exe (step $n) failed for ${datea}; see ${ICBC_DIR}/output.real_${n}.exe"
         exit 1
      endif

      #  move output files to storage
      set gdate = (`echo $date1 0 -g | ${DART_DIR}/models/wrf/work/advance_time`)
      ${MOVE} wrfinput_d01 ${OUTPUT_DIR}/${datea}/wrfinput_d01_${gdate[1]}_${gdate[2]}_mean
      if ( $n == 1 ) ${MOVE} wrfbdy_d01 ${OUTPUT_DIR}/${datea}/wrfbdy_d01_${gdatef[1]}_${gdatef[2]}_mean

      @ n++

   end

   # moving log files
   ${MOVE} metgrid.log ungrib.log output* ${OUTPUT_DIR}/${datea}/logs/
   set datea  = `echo $datea $ASSIM_INT_HOURS | ${DART_DIR}/models/wrf/work/advance_time`
   # move to next time, or exit if final time is reached
   if ( $datea == $datefnl) then
      echo "Reached the final date "
      echo "Script exiting normally"
      exit 0
   endif
   echo "starting next time: $datea"
end

exit 0

