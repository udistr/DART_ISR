# Create an ISR_V3 experiment from a copy of the package in $DART_DIR/models/wrf/ISR_V3.
# usage (bash):  source env_isr.sh [experiment_directory]
#   default experiment directory: /shared/DART/ISR_V3
conda activate gcc_env
export DART_DIR=/shared/DART/DART
export BASE_DIR=${1:-/shared/DART/ISR_V3}

if [ -e "$BASE_DIR/scripts/param.csh" ]; then
   echo "ERROR: $BASE_DIR already contains an experiment; choose another directory"
   return 1 2>/dev/null || exit 1
fi

mkdir -p $BASE_DIR
cd $BASE_DIR
mkdir -p icbc output perts template scripts
cp -R ${DART_DIR}/models/wrf/ISR_V3/scripts/*  $BASE_DIR/scripts
cp -R ${DART_DIR}/models/wrf/ISR_V3/template/* $BASE_DIR/template

cd $BASE_DIR/scripts
sed -i "s|\<EXP_DIR\>|$BASE_DIR|g" param.csh

# create the directory structure and copy executables into place
./setup.csh param.csh
