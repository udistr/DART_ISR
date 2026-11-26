#!/bin/csh

if ( $#argv > 0 ) then
  set dateinit   = ${1} # starting date
  set datefnl   =  ${2} # target date   YYYYMMDDHH  # set this appropriately 
  set paramfile = `readlink -f ${3}` # Get absolute path for param.csh 
  setenv restore 1   # set the restore variable
else
  set dateinit  = 2020010800
  set datefnl   = 2020011000
  set paramfile = `readlink -f param.csh`
endif

source $paramfile
cd ${SHELL_SCRIPTS_DIR}

# the initial ensemble and the boundary perturbations need the perturbation bank
set nbank = `ls ${PERTS_DIR}/pert_bank_mem_*.nc |& grep -c 'pert_bank_mem_.*\.nc$'`
if ( $nbank < $NUM_ENS ) then
  echo "ERROR: found $nbank perturbation bank files in ${PERTS_DIR}, need at least NUM_ENS=$NUM_ENS."
  echo "       Run gen_pert_bank.csh first (see the comments at its top)."
  exit 1
endif
cp ${TEMPLATE_DIR}/input.nml.template input.nml
set datea  = `echo $dateinit $ASSIM_INT_HOURS | ${DART_DIR}/models/wrf/work/advance_time`
set dateb  = `echo $datea $ASSIM_INT_HOURS | ${DART_DIR}/models/wrf/work/advance_time`

# get data and run ungrib.exe, metgrid.exe and real.exe (skipped if already done,
# e.g. because gen_pert_bank.csh needed the first wrfinput)
set gda = (`echo $datea 0 -g | ${DART_DIR}/models/wrf/work/advance_time`)
if ( -e ${OUTPUT_DIR}/${dateinit}/wrfbdy_d01_${gda[1]}_${gda[2]}_mean ) then
  echo "initial and boundary conditions for ${dateinit} already exist"
else
  ./gen_retro_icbc.csh ${dateinit} ${datea} ${paramfile}
endif

# run ensemble of simulations for the next time step
./init_ensemble_var.csh ${dateinit} ${paramfile}

# generate first inflation - moved into init_ensemble_var.csh

# observations for the first analysis (get_obs.csh downloads the MADIS days it needs)
./get_obs.csh ${datea} ${paramfile}

# run it again for the next assimilation window
./gen_retro_icbc.csh ${datea} ${dateb} ${paramfile}

./driver.csh ${datea} ${datefnl} ${paramfile} 

#nohup ./driver.csh ${datea} ${datefnl} ${paramfile}  > run_all_log.out 2>&1 &
#nohup ./driver.csh ${datea} ${datefnl} ${paramfile} > & output.log &

