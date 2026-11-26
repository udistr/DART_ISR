#!/bin/csh
#
# DART software - Copyright UCAR. This open source software is provided
# by UCAR, "as is", without charge, subject to all terms of use at
# http://www.image.ucar.edu/DAReS/DART/DART_download

# TJH   ADAPTIVE_INFLATION is disconnected from input.nml
# TJH   ASSIM_INT_HOURS  is implicit in (ALL) the scripts except assim_advance.csh
#                        ASSIM_INT_MINUTES support needs to be added to param.csh,
#                        it is referenced in assim_advance.csh but not declared in param.csh

# MPI: WRF, real.exe, WRFDA and DART are built with the Open MPI (5.x) of the
# gcc_env conda environment. The login profile (/etc/profile.d/zippy_efa.sh)
# puts Amazon's Open MPI (4.x) first in PATH, and its mpirun cannot start these
# programs as one parallel job. Every script sources this file, so this makes
# mpirun consistent no matter which shell started the run.
if ( "$PATH" !~ /shared/miniconda3/envs/gcc_env/bin:* ) then
   setenv PATH /shared/miniconda3/envs/gcc_env/bin:${PATH}
endif

# Set up environment. Current settings are for NCAR's Derecho
#module load nco          # set this appropriately #%%%#
#module load ncl/6.6.2    # set this appropriately #%%%#

#  Set the assimilation parameters
set NUM_ENS            = 30
set ASSIM_INT_MINUTES  = 0   # 0 means use ASSIM_INT_HOURS
set ASSIM_INT_HOURS    = 6   # ignored if ASSIM_INT_MINUTES > 0
set IC_PERT_SCALE      = 0.25
set ADAPTIVE_INFLATION = 1   # set to 1 if using adaptive inflation to tell the scripts to look for the files
set NUM_DOMAINS        = 1

#  Directories where things are run
#  IMPORTANT: Scripts provided rely on this directory structure and names relative to BASE_DIR.
#              Do not change, otherwise tutorial will fail.    
set BASE_DIR         = EXP_DIR     # set this appropriately #%%%#
set RUN_DIR          = ${BASE_DIR}/rundir
set TEMPLATE_DIR     = ${BASE_DIR}/template
set OBSPROC_DIR      = ${BASE_DIR}/obsproc
set OUTPUT_DIR       = ${BASE_DIR}/output
set ICBC_DIR         = ${BASE_DIR}/icbc
set POST_STAGE_DIR   = ${BASE_DIR}/post
set OBS_DIAG_DIR     = ${BASE_DIR}/obs_diag
set PERTS_DIR        = ${BASE_DIR}/perts

#  Assign path to DART, WRF, WPS and WRFDA build
set SHELL_SCRIPTS_DIR = ${BASE_DIR}/scripts
set DART_DIR          = /shared/DART/DART                     # set this appropriately #%%%#
set WRF_DM_SRC_DIR    = /shared/DART/WRFV4.6.1/WRF                    # set this appropriately #%%%#
set WPS_SRC_DIR       = /shared/DART/WRFV4.6.1/WPS                      # set this appropriately #%%%#
set VAR_SRC_DIR       = /shared/DART/WRFV4.6.1/WRFDA/WRFDA                    # set this appropriately #%%%#

# for generating wrf template files
set GEO_FILES_DIR     = /shared/WPS_GEOG            # set this appropriately #%%%#
set GRIB_DATA_DIR     = ${ICBC_DIR}/grib_data                     # set this appropriately #%%%#
set GRIB_SRC          = 'ERA-interim.pl'                                     # set this appropriately #%%%#

# list of variables for extraction and cycling
# select variables to extract from wrfout d01 at the end of the cycle (saved in the priors)
set extract_vars_a   = ( U V P PB PH PHB THM MU QVAPOR QCLOUD QRAIN QICE QSNOW QGRAUP \
                         U10 V10 T2 Q2 PSFC TSLB SMOIS TSK RAINC RAINNC GRAUPELNC )
# select variables to extract from wrfout d02 and above at the end of the cycle (saved in the priors)
set extract_vars_b   = ( U V W P PB PH PHB THM MU QVAPOR QCLOUD QRAIN QICE QSNOW QGRAUP \
                         U10 V10 T2 Q2 PSFC TSLB SMOIS TSK RAINC RAINNC GRAUPELNC \
                         REFL_10CM VT_DBZ_WT )
# select variables from the priors to use in the initialization (saved in the priors and extracted for new wrf cycle)
set cycle_vars_a     =   ( U V P PB PH PHB THM MU QVAPOR QCLOUD QRAIN QICE QSNOW QGRAUP \
                         U10 V10 T2 Q2 PSFC TSLB SMOIS TSK RAINC RAINNC GRAUPELNC )
# select assimilated variables (variables for which posterior is calculated)
set increment_vars_a = ( U V PH THM MU QVAPOR QCLOUD QRAIN QICE QSNOW QGRAUP U10 V10 T2 Q2 PSFC )

#  Diagnostic parameters
set OBS_VERIF_DAYS      = 1

#  Generic queuing system parameters
set SUPER_PLATFORM          = aws
set COMPUTER_CHARGE_ACCOUNT = ec2-user                 # set this appropriately #%%%#
set EMAIL                   = ilya@volcani.agri.gov.il                 # set this appropriately #%%%#

if ( $SUPER_PLATFORM == 'derecho' ) then
   # Derecho values (uses 'PBS' queueing system) 
   # Set these appropriately for your PBS system  #%%%#  
   set FILTER_QUEUE       = main
   set FILTER_PRIORITY    = premium
   set FILTER_TIME        = 0:35:00
   set FILTER_NODES       = 2
   set FILTER_PROCS       = 128
   set FILTER_MPI         = 128
   set ADVANCE_QUEUE      = main
   set ADVANCE_PRIORITY   = premium
   set ADVANCE_TIME       = 0:20:00
   set ADVANCE_NODES      = 1
   set ADVANCE_PROCS      = 128
   set ADVANCE_MPI        = 128
else if ( $SUPER_PLATFORM == 'aws' ) then
   set FILTER_NODES       = 1
   set FILTER_MPI         = 32
   set FILTER_PROCS       = 32
   set FILTER_NODES_F     = 1
   set FILTER_MPI_F       = 96
   set FILTER_PROCS_F     = 96
   set FILTER_TIME        = 0:35:00
   set ADVANCE_TIME       = 2:00
else
   # 'LSF' queueing system example
   # Set these appropriately for your LSF or Slurm system #%%%# 
   set FILTER_QUEUE        = regular
   set FILTER_TIME         = 0:40
   set FILTER_CORES        = 512
   set ADVANCE_QUEUE       = regular
   set ADVANCE_TIME        = 0:18
   set ADVANCE_CORES       = 64
   set FILTER_PTILE        = 16
   set ADVANCE_PTILE       = 16
endif

#  Archive to S3 (archive_s3.csh, started by driver.csh after every cycle)
#  The experiment goes to ${S3_PREFIX}/<name of BASE_DIR>/output/<YYYYMMDDHH>/
set S3_ARCHIVE        = 1                    # 1: upload every finished cycle, 0: no archiving
set S3_PREFIX         = s3://agrocl/DART
set S3_KEEP_LOCAL     = 2                    # cycles kept on disk; older cycles are deleted locally
                                             # only after their upload was verified (0: never delete)

#  MADIS folders
setenv MADIS_DATA /shared/DART/MADIS
setenv MADIS_STATIC /shared/DART/MADIS/madisbin/static
setenv MADIS_BIN /shared/DART/MADIS/madisbin/bin/

# IMS folder
# This folder contains download script with token that can't be shared
# The folder also includes archived data
set IMS_DATA          = /shared/DART/IMS

#  System specific commands
setenv   REMOVE 'rm -rf'
setenv   COPY 'cp -pfr'
setenv   MOVE 'mv -f'
setenv   LINK 'ln -fs'
setenv   WGET /usr/bin/wget
setenv   LIST 'ls'

exit 0

