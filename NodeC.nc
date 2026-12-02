/**
 * ANDES Lab - University of California, Merced
 * This class provides the basic functions of a network node.
 *
 * @author UCM ANDES Lab
 * @date   2013/09/03
 *
 */

#include <Timer.h>
#include "includes/CommandMsg.h"
#include "includes/packet.h"

configuration NodeC{
}
implementation {
    components MainC;
    components Node;
    components new AMReceiverC(AM_PACK) as GeneralReceive;

    Node -> MainC.Boot;

    Node.Receive -> GeneralReceive;

    components ActiveMessageC;
    Node.AMControl -> ActiveMessageC;

    components CommandHandlerC;
    Node.CommandHandler -> CommandHandlerC;

    components FloodingC;
    Node.Flooding -> FloodingC.Flooding;

    components NeighborDiscoveryC;
    Node.NeighborDiscovery -> NeighborDiscoveryC.NeighborDiscovery;

    components DistanceVectorC;
    Node.RoutingTable -> DistanceVectorC.RoutingTable;
    Node.DVRecieve -> DistanceVectorC.DVRecieve;

    components IPC;
    Node.IP -> IPC.IP;
    IPC.Routing -> DistanceVectorC.Routing;

    components TransportC;
    components SocketP;

    components new TimerMilliC() as SocketAppTimer;

    Node.Transport -> SocketP.Transport;

    SocketP.MidTransport -> TransportC.MidTransport;

    Node.SocketAppTimer -> SocketAppTimer;
}
