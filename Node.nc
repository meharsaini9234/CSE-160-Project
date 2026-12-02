/*
 * ANDES Lab - University of California, Merced
 * This class provides the basic functions of a network node.
 *
 * @author UCM ANDES Lab
 * @date   2013/09/03
 */

#include <Timer.h>
#include "includes/command.h"
#include "includes/packet.h"
#include "includes/CommandMsg.h"
#include "includes/sendInfo.h"
#include "includes/channels.h"
#include "includes/transportPacket.h"
#include "includes/socket.h"

module Node {
   uses interface Boot;

   uses interface SplitControl as AMControl;
   uses interface Receive;

   uses interface CommandHandler;

   uses interface Flooding;
   uses interface NeighborDiscovery;
   uses interface RoutingTable;
   uses interface IP;
   uses interface DVRecieve;
   
   uses interface Transport;
   uses interface Timer<TMilli> as SocketAppTimer;
}

implementation {
   #define TCP_VERBOSE_APP 1

   pack sendPackage;
   uint16_t pingSequence = 0;

   socket_t listenerFd = SOCKET_INVALID_FD;

   typedef struct{
      bool used;
      socket_t fd;
      uint8_t localPort;
      uint16_t remoteAddress;
      uint8_t remotePort;
      uint16_t bytesWritten;
      uint16_t bytesRead;
   }stream_client_t;

   typedef struct{
      bool used;
      socket_t fd;
      bool paused;
      uint16_t bytesReceived;
   }stream_server_t;

   stream_client_t clients[2];
   stream_server_t servers[2];

   // Prototypes
   void makePack(
      pack *Package,
      uint16_t src,
      uint16_t dest,
      uint16_t TTL,
      uint16_t protocol,
      uint16_t seq,
      uint8_t *payload,
      uint8_t length
   );


   event void Boot.booted() {
      call AMControl.start();
      call SocketAppTimer.startPeriodic(100);

      dbg(GENERAL_CHANNEL, "Booted\n");
   }


   event void AMControl.startDone(error_t err) {

      if (err == SUCCESS) {
         dbg(GENERAL_CHANNEL, "Radio On\n");
         call NeighborDiscovery.start();
         call RoutingTable.start(); //initialize routing table
      }
      else {
         // Retry until successful
         call AMControl.start();
      }
   }


   event void AMControl.stopDone(error_t err) {}


   event message_t* Receive.receive(message_t* msg, void* payload, uint8_t len){
      if(len == sizeof(pack)){
         pack* myMsg = (pack*) payload;

         if(myMsg->protocol == PROTOCOL_CMD && myMsg->payload[0] == 'N' && myMsg->payload[1] == 'D'){
            call NeighborDiscovery.receive(*myMsg);
         }

         else if(myMsg->protocol == PROTOCOL_PING || myMsg->protocol == PROTOCOL_PINGREPLY || myMsg->protocol == PROTOCOL_TCP){
            call IP.receive(*myMsg);
         }

        // DV stuff
         else if(myMsg->protocol == PROTOCOL_DV){
            call DVRecieve.recieve(*myMsg);
         }

         else{   
            call Flooding.receive(*myMsg);   
         }
      }

      return msg;
   }


   event void CommandHandler.ping(
      uint16_t destination,
      uint8_t *payload) {

      dbg(GENERAL_CHANNEL, "PING EVENT\n");

      makePack(
         &sendPackage,
         TOS_NODE_ID,
         destination,
         MAX_TTL,
         PROTOCOL_PING,
         pingSequence++,
         payload,
         PACKET_MAX_PAYLOAD_SIZE
      );

      call IP.send(sendPackage);
   }
   event void CommandHandler.pingTTL(
      uint16_t destination,
      uint8_t ttl, 
      uint8_t *payload){
      dbg(GENERAL_CHANNEL, "PING EVENT with TTL %u\n", ttl);

      makePack(
         &sendPackage,
         TOS_NODE_ID,
         destination,
         ttl,
         PROTOCOL_PING,
         pingSequence++,
         payload,
         PACKET_MAX_PAYLOAD_SIZE
      );

      call IP.send(sendPackage);
   }
   event void IP.delivered(pack msg){
      if(msg.protocol == PROTOCOL_PING){
         dbg(ROUTING_CHANNEL, "Node %u received PING from %u\n", TOS_NODE_ID, msg.src);
      }
    else if(msg.protocol == PROTOCOL_PINGREPLY){
        dbg(ROUTING_CHANNEL, "Node %u received PING REPLY from %u\n", TOS_NODE_ID, msg.src);
      }
   }


   event void CommandHandler.printNeighbors() {
      call NeighborDiscovery.print();
   }

   event void CommandHandler.printRouteTable() {
      call RoutingTable.printTable();
   }

   event void CommandHandler.printLinkState() {}

   event void CommandHandler.printDistanceVector() {}

   event void CommandHandler.setTestServer(uint8_t listenPort) {
      int16_t fd;
      socket_addr_t addr;

      if(listenerFd != SOCKET_INVALID_FD){
         return;
      }

      fd = call Transport.socket();

      if(fd < 0){
         return;
      }

      addr.addr = TOS_NODE_ID;
      addr.port = listenPort;

      if(call Transport.bind(fd, &addr) != SUCCESS){
         call Transport.close(fd);
         return;
      }

      if(call Transport.listen(fd, 2) != SUCCESS){
         call Transport.close(fd);
         return;
      }

      listenerFd = fd;

      dbg(TRANSPORT_CHANNEL, "node=%u LISTEN fd=%u port=%u\n", TOS_NODE_ID, listenerFd, listenPort);
   }

   event void CommandHandler.setTestClient(
      uint16_t serverAddress,
      uint8_t srcPort,
      uint8_t destPort,
      uint16_t transferBytes){

      uint8_t i;
      int16_t fd;
      socket_addr_t localAddr;
      socket_addr_t remoteAddr;

      for(i = 0; i < 2; i++){
         if(!clients[i].used){
            break;
         }
      }

      if(i == 2){
         return;
      }

      fd = call Transport.socket();

      if(fd < 0){
         return;
      }

      localAddr.addr = TOS_NODE_ID;
      localAddr.port = srcPort;

      if(call Transport.bind(fd, &localAddr) != SUCCESS){
         call Transport.close(fd);
         return;
      }

      remoteAddr.addr = serverAddress;
      remoteAddr.port = destPort;

      if(call Transport.connect(fd, &remoteAddr) != SUCCESS){
         call Transport.close(fd);
         return;
      }

      clients[i].used = TRUE;
      clients[i].fd = fd;
      clients[i].localPort = srcPort;
      clients[i].remoteAddress = serverAddress;
      clients[i].remotePort = destPort;
      clients[i].bytesWritten = 0;
      clients[i].bytesRead = 0;

      dbg(TRANSPORT_CHANNEL, "node=%u CONNECT fd=%u remote=%u:%u\n",TOS_NODE_ID, fd, serverAddress, destPort);
   }
   
   task void consumeTestData(){
      uint8_t slot;
      uint8_t buffer[11];
      uint8_t count;
      uint8_t i;
      uint8_t expected;
      uint8_t readSomething = FALSE;

      for(slot = 0; slot < 2; slot++){
         test_receiver_t* r = &testReceivers[slot];

         if(!r->used || r->paused){
            continue;
         }

         count = call MidTransport.read(r->remoteAddress, r->localPort, r->remotePort, buffer, sizeof(buffer));

         if(count == 0){
            if(r->failed){
               dbg(TRANSPORT_CHANNEL, "node=%u APP_RECEIVER_RELEASED consumed=%u\n", TOS_NODE_ID, r->consumed);
               reportTestResult(r);
               r->used = FALSE;
            }
            continue;
         }

         readSomething = TRUE;

         for(i = 0; i < count; i++){
            expected = (uint8_t)(r->consumed % 256);

            if(buffer[i] != expected){
               r->mismatches++;
               dbg(TRANSPORT_CHANNEL, "node=%u DATA_MISMATCH peer=%u offset=%u got=%u expected=%u\n", TOS_NODE_ID, r->remoteAddress, r->consumed, buffer[i], expected);
            }
            r->consumed++;
        }
         #if TCP_VERBOSE_APP
         dbg(TRANSPORT_CHANNEL, "node=%u conn=%u:%u->%u:%u APP_CONSUMED total=%u expected=%u mismatches=%u\n", TOS_NODE_ID, TOS_NODE_ID, r->localPort, r->remoteAddress, r->remotePort, r->consumed, r->expectedBytes, r->mismatches);
         #endif
      }


      if(readSomething){
         post consumeTestData();
      }
   }
 
   task void produceTestData(){
      uint8_t buffer[11];
      uint8_t requested;
      uint8_t accepted;
      uint8_t i;
      uint8_t batch;
      uint16_t remaining;
      uint8_t bufferFull = FALSE;

      if(!testActive || !testEstablished){
         return;
      }

      for(batch = 0; batch < 8; batch++){
         if(testAccepted >= testTransferBytes){
            break;
          }

         remaining = testTransferBytes - testAccepted;

         requested = remaining > sizeof(buffer) ? sizeof(buffer) : (uint8_t)remaining;

         for(i = 0; i < requested; i++){
            buffer[i] = (uint8_t)((testAccepted + i) % 256);
         }

         accepted = call MidTransport.write(testRemoteAddress, testLocalPort, testRemotePort, buffer, requested);

         if(accepted == 0){
            bufferFull = TRUE;
            break;
         }

         testAccepted += accepted;

         #if TCP_VERBOSE_APP
            dbg(TRANSPORT_CHANNEL, "node=%u conn=%u:%u->%u:%u APP_WRITE accepted=%u total=%u expected=%u\n", TOS_NODE_ID, TOS_NODE_ID, testLocalPort, testRemoteAddress, testRemotePort, accepted, testAccepted, testTransferBytes);
         #endif
         
         if(accepted < requested){
            bufferFull = TRUE;
            break;
         }
      }

      if(testAccepted == testTransferBytes){
         dbg(TRANSPORT_CHANNEL, "node=%u APP_ALL_BYTES_ACCEPTED total=%u\n", TOS_NODE_ID, testAccepted);
         testActive = FALSE;
         return;
      }

      if(!bufferFull){
          post produceTestData();
      }
   }

   event void CommandHandler.setClientClose(
      uint16_t serverAddress,
      uint8_t srcPort,
      uint8_t destPort){

      uint8_t i;

      for(i = 0; i < 2; i++){
         if(clients[i].used && clients[i].remoteAddress == serverAddress && clients[i].localPort == srcPort && clients[i].remotePort == destPort){
            call Transport.close(clients[i].fd);
            return;
         }
      }
   }

   event void CommandHandler.setPauseReceiver(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort){
   }

   event void CommandHandler.setResumeReceiver(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort){
   }

   event void CommandHandler.setExpectTransfer(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort, uint16_t expectedBytes){
   }

   event void CommandHandler.setAppServer() {}

   event void CommandHandler.setAppClient() {}

   event void SocketAppTimer.fired(){
      uint8_t i;
      int16_t fd;
      int16_t state;

      if(listenerFd != SOCKET_INVALID_FD){
         for(i = 0; i < 2; i++){

            if(servers[i].used){
               continue;
            }

            fd = call Transport.accept(listenerFd);

            if(fd == SOCKET_ERR_WOULD_BLOCK){
               break;
            }

            if(fd < 0){
               break;
            }

            servers[i].used = TRUE;
            servers[i].fd = fd;
            servers[i].paused = FALSE;
            servers[i].bytesReceived = 0;

            dbg(TRANSPORT_CHANNEL, "node=%u ACCEPT fd=%u listener=%u\n", TOS_NODE_ID, fd, listenerFd);
         }
      }

      for(i = 0; i < 2; i++){
         if(!clients[i].used){
            continue;
         }

         state = call Transport.status(clients[i].fd);

         if(state == SOCK_CONNECTED){
            // Future client read/write logic
         }
         else if(state == SOCK_FAILED){
            dbg(TRANSPORT_CHANNEL, "node=%u CONNECTION_FAILED fd=%u\n", TOS_NODE_ID, clients[i].fd);
            call Transport.close(clients[i].fd);
            clients[i].used = FALSE;
        }
      }
   }


   void makePack(
      pack *Package,
      uint16_t src,
      uint16_t dest,
      uint16_t TTL,
      uint16_t protocol,
      uint16_t seq,
      uint8_t *payload,
      uint8_t length) {

      Package->src = src;
      Package->dest = dest;
      Package->TTL = TTL;
      Package->seq = seq;
      Package->protocol = protocol;

      memcpy(
         Package->payload,
         payload,
         length
      );
   }
}