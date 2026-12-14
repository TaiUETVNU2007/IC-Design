source /home/apps/synopsys/env.sh
source /home/apps/mentor/calibre/2015/env.sh
source /home/apps/mentor/env.sh
export OPENRAM_HOME=/home/dkit/FreePDK45/OpenRAM/compiler
export OPENRAM_TECH=/home/dkit/FreePDK45/OpenRAM/technology
export PYTHONHOME=/home/apps/python/python36
export PATH=$PYTHONHOME/bin:$PATH
export PYTHONPATH=$PYTHONHOME:$OPENRAM_HOME
export FREEPDK45=/home/dkit/FreePDK45/FreePDK45
#python3 $OPENRAM_HOME/openram.py -c -v dpram_1rw_1r_128x8.py
#python3 $OPENRAM_HOME/openram.py -c -v dpram_1rw_1r_128x12.py
#python3 $OPENRAM_HOME/openram.py -c -v dpram_1rw_1r_128x72.py
#python3 $OPENRAM_HOME/openram.py -c -v dpram_1rw_1r_128x9.py
python3 $OPENRAM_HOME/openram.py -c -v dpram_1rw_1r_256x8.py
python3 $OPENRAM_HOME/openram.py -c -v dpram_1rw_1r_256x9.py
python3 $OPENRAM_HOME/openram.py -c -v dpram_1rw_1r_256x12.py
