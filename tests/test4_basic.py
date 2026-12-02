import sys
import os

sys.path.insert(0, os.path.abspath(
    os.path.join(os.path.dirname(__file__), "..")
))

from TestSim import TestSim

s = TestSim()

s.loadTopo("dv_line4.topo")
s.loadNoise("no_noise.txt")
s.bootAll()

s.addChannel("command")
s.addChannel("routing")
s.addChannel("Project3TGen")
s.addChannel("Project4Socket")
s.addChannel("Project4App")

# Wait for routing convergence
s.runTime(100)

# Start server
s.cmdStreamServer(4, 41)
s.runTime(10)

# Prepare client and establish connection
s.cmdStreamClient(1, 10, 4, 41, "A")
s.runTime(50)

# Start message transfer
s.cmdStreamStart(1, 10)
s.runTime(500)

# Allow connection cleanup
s.runTime(200)
