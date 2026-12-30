"""The real client and Director without the dashboard, for tools/headless.sh.

The bot answers screens and trades only while a client says it is there.
"""
import logging
import os
import sys
import time

GAME = os.path.abspath(sys.argv[1])
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
os.environ['ANTFARM_DF_DIR'] = GAME
os.chdir(GAME)                      # state/ and antfarm.log stay in the copy too
logging.basicConfig(filename=os.path.join(GAME, 'director.log'), level=logging.INFO, force=True)

from antfarm.client import DFClient          # noqa: E402  (needs the variable above)
from antfarm.engine import AntfarmEngine     # noqa: E402

client = DFClient()
client.connect()
engine = AntfarmEngine(client)
engine.start()
engine.set_mode('director')
while True:
    client.send_cmd('ping')
    time.sleep(0.1)
