#!/bin/csh
#
# DART software - Copyright UCAR. This open source software is provided
# by UCAR, "as is", without charge, subject to all terms of use at
# http://www.image.ucar.edu/DAReS/DART/DART_download
#
# gen_pert_bank.csh - build the bank of WRFDA random (CV3) perturbations that
#                     init_ensemble_var.csh (initial ensemble) and
#                     new_advance_model.csh (lateral boundaries) draw from.
#
#   usage: ./gen_pert_bank.csh param.csh YYYYMMDDHH
#
# Run once per domain, after setup.csh and after gen_retro_icbc.csh has made
#   ${OUTPUT_DIR}/YYYYMMDDHH/wrfinput_d01_<gday>_<gsec>_mean
# which is used as the first guess. One Slurm job per bank member is submitted;
# wait for all of them to finish before running run_all.csh.
#
# Output: ${PERTS_DIR}/pert_bank_mem_<n>.nc, n = 1..num_ens, holding the
# perturbed-minus-unperturbed U, V, T, QVAPOR and MU. WRFDA writes T (dry
# theta) and THM consistently; with use_theta_m = 0 they are the same, so the
# T perturbation is added to THM by add_bank_perts.py.

if ( $#argv != 2 ) then
   echo "usage: $0 param.csh YYYYMMDDHH"
   exit 1
endif

set paramfile = `readlink -f ${1}`
set datea     = ${2}
source $paramfile

set work_dir  = ${PERTS_DIR}/work           # one sub-directory per bank member
set save_dir  = ${PERTS_DIR}                # final pert_bank_mem_<n>.nc files
set wrfda_dir = ${RUN_DIR}/WRF_RUN          # WRF/WRFDA run-time files, da_wrfvar.exe, be.dat

set IC_PERT_SCALE  = 0.009
set IC_HORIZ_SCALE = 0.8
set IC_VERT_SCALE  = 0.8
set num_ens = 100        # bank size: at least NUM_ENS, 3-4 x NUM_ENS is suggested

if ( $num_ens < $NUM_ENS ) then
   echo "ERROR: bank size num_ens=$num_ens is smaller than NUM_ENS=$NUM_ENS"
   exit 1
endif
if ( ! -x ${wrfda_dir}/da_wrfvar.exe || ! -e ${wrfda_dir}/be.dat ) then
   echo "ERROR: ${wrfda_dir} must contain da_wrfvar.exe and be.dat (run setup.csh first)"
   exit 1
endif

mkdir -p ${work_dir} ${save_dir}
cd ${work_dir}
cp ${TEMPLATE_DIR}/input.nml.template input.nml     # advance_time needs an input.nml

set gdate = (`echo $datea 0h -g | ${DART_DIR}/models/wrf/work/advance_time`)
set wdate =  `echo $datea 0h -w | ${DART_DIR}/models/wrf/work/advance_time`
set yyyy  = `echo $datea | cut -b1-4`
set mm    = `echo $datea | cut -b5-6`
set dd    = `echo $datea | cut -b7-8`
set hh    = `echo $datea | cut -b9-10`

set fg = ${OUTPUT_DIR}/${datea}/wrfinput_d01_${gdate[1]}_${gdate[2]}_mean
if ( ! -e $fg ) then
   echo "ERROR: $fg not found; run gen_retro_icbc.csh for ${datea} first"
   exit 1
endif

set n = 1
while ( $n <= $num_ens )

   set mdir = ${work_dir}/mem_${n}
   mkdir -p ${mdir}
   cd ${mdir}
   ${REMOVE} wrfvar_output wrfinput_d01 orig_data.nc pert_data.nc namelist.input gen_pert_${n}.csh

   # link (not copy) the run-time files: 100 copies of WRF_RUN would be large
   ln -sf ${wrfda_dir}/* .
   ${REMOVE} namelist.input
   ln -sf ${fg} fg

   # prep the namelist to run wrfvar
   @ seed_array2 = $n * 10
   cat >! script.sed << EOF
   /run_hours/c\
   run_hours                  = 0,
   /run_minutes/c\
   run_minutes                = 0,
   /run_seconds/c\
   run_seconds                = 0,
   /start_year/c\
   start_year                 = 1*${yyyy},
   /start_month/c\
   start_month                = 1*${mm},
   /start_day/c\
   start_day                  = 1*${dd},
   /start_hour/c\
   start_hour                 = 1*${hh},
   /start_minute/c\
   start_minute               = 1*00,
   /start_second/c\
   start_second               = 1*00,
   /end_year/c\
   end_year                   = 1*${yyyy},
   /end_month/c\
   end_month                  = 1*${mm},
   /end_day/c\
   end_day                    = 1*${dd},
   /end_hour/c\
   end_hour                   = 1*${hh},
   /end_minute/c\
   end_minute                 = 1*00,
   /end_second/c\
   end_second                 = 1*00,
   /analysis_date/c\
   analysis_date = \'${wdate}.0000\',
   s/PERT_SCALING/${IC_PERT_SCALE}/
   s/HORIZ_SCALE/${IC_HORIZ_SCALE}/
   s/VERT_SCALE/${IC_VERT_SCALE}/
/seed_array1/c\seed_array1 = ${datea},
/seed_array2/c\seed_array2 = $seed_array2,
EOF
   sed -f script.sed ${TEMPLATE_DIR}/namelist.input.3dvar >! namelist.input

   # batch job: run WRFDA, then store perturbed minus unperturbed fields
   cat >! gen_pert_${n}.csh << EOF
#!/bin/bash
#SBATCH --partition=compute
#SBATCH --get-user-env
#SBATCH --export=ALL
#SBATCH -J pertbank${n}
#SBATCH --output=gen_pert.%j.out
#SBATCH --error=gen_pert.%j.err
#SBATCH --nodes=1
#SBATCH --ntasks=4
#SBATCH --cpus-per-task=1
#SBATCH --mem=8G

cd ${mdir}
# conda Open MPI (same as da_wrfvar.exe); param.csh put it first in PATH
mpirun -np 4 ./da_wrfvar.exe >& output.wrfvar
if [ ! -e wrfvar_output ]; then echo "da_wrfvar.exe failed, see ${mdir}/output.wrfvar"; exit 1; fi
mv wrfvar_output wrfinput_d01

/shared/miniconda3/envs/gcc_env/bin/ncks -h -F -A -a -v U,V,T,QVAPOR,MU fg           orig_data.nc
/shared/miniconda3/envs/gcc_env/bin/ncks -h -F -A -a -v U,V,T,QVAPOR,MU wrfinput_d01 pert_data.nc
/shared/miniconda3/envs/gcc_env/bin/ncdiff pert_data.nc orig_data.nc pert_bank_mem_${n}.nc
mv pert_bank_mem_${n}.nc ${save_dir}/pert_bank_mem_${n}.nc
rm -f orig_data.nc pert_data.nc wrfinput_d01
EOF

   sbatch gen_pert_${n}.csh
   @ n++
end

echo "submitted $num_ens perturbation jobs; output goes to ${save_dir}"
exit 0
