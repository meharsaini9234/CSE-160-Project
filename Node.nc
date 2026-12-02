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
   #define STREAM_MESSAGE_SIZE 256
   #define STREAM_WRITE_SIZE 31
   #define STREAM_READ_SIZE 7
   #define STREAM_SECOND_MESSAGE_SIZE 32

   pack sendPackage;
   uint16_t pingSequence = 0;

   socket_t listenerFd = SOCKET_INVALID_FD;
   uint8_t listenerPort = 0;

   typedef struct{
      bool used;
      socket_t fd;

      uint8_t localPort;
      uint16_t remoteAddress;
      uint8_t remotePort;

      uint8_t tag;
      bool started;
      bool closing;
      bool established;
      bool ioFailed;
      bool keepOpen;
      bool messageComplete;

      uint16_t messageLength;
      uint16_t messagesCompleted;
      uint16_t bytesWritten;
      uint16_t bytesRead;
      uint16_t mismatches;
   }stream_client_t;

   typedef struct{
      bool used;
      socket_t fd;
      bool paused;

      uint16_t remoteAddress;
      uint8_t localPort;
      uint8_t remotePort;

      uint16_t bytesReceived;
      uint16_t bytesEchoed;

      uint8_t pendingEcho[STREAM_READ_SIZE];
      uint8_t pendingLength;
      uint8_t pendingOffset;
      uint16_t messagesReceived;
      uint16_t currentMessageLength;

      bool closing;
      bool ioFailed;
   }stream_server_t;

   stream_client_t clients[2];
   stream_server_t servers[2];

   uint8_t generateMessageByte(uint8_t tag, uint16_t offset, uint16_t messageLength){
      if(offset == 0){
         return '[';
      }

      if(offset == 1){
         return tag;
      }

      if(offset == 2){
         return ']';
      }

      if(offset == messageLength - 1){
         return '\n';
      }

      return 'A' + ((offset - 3) % 26);
   }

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

   #ifdef PROJECT4_API_TEST
   void testSocketAPI() {
      int16_t fds[MAX_NUM_OF_SOCKETS];
      int16_t result;
      uint8_t i;
      socket_addr_t addr;

      result = call Transport.close(0);
      dbg(APP_CHANNEL, "API_TEST BAD_FD result=%d expected=%d\n",
         result, SOCKET_ERR_BAD_FD);

      for(i = 0; i < MAX_NUM_OF_SOCKETS; i++) {
         fds[i] = call Transport.socket();
         dbg(APP_CHANNEL, "API_TEST ALLOC index=%u fd=%d\n",
            i, fds[i]);
      }

      result = call Transport.socket();
      dbg(APP_CHANNEL, "API_TEST EXHAUSTION result=%d expected=%d\n",
         result, SOCKET_ERR_NO_RESOURCES);

      addr.addr = TOS_NODE_ID;
      addr.port = 50;

      result = call Transport.bind(fds[0], &addr);
      dbg(APP_CHANNEL, "API_TEST FIRST_BIND result=%d expected=0\n",
         result);

      result = call Transport.bind(fds[1], &addr);
      dbg(APP_CHANNEL, "API_TEST DUPLICATE_BIND result=%d expected=%d\n",
         result, SOCKET_ERR_ADDRESS_IN_USE);

      for(i = 0; i < MAX_NUM_OF_SOCKETS; i++) {
         if(fds[i] > 0) {
               call Transport.close(fds[i]);
         }
      }
   }
   #endif
   
   event void Boot.booted() {

   #ifdef PROJECT4_API_TEST
      if(TOS_NODE_ID == 1) {
         testSocketAPI();
      }
   #endif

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
      listenerPort = listenPort;

      dbg(APP_CHANNEL, "node=%u LISTEN fd=%u port=%u\n", TOS_NODE_ID, listenerFd, listenPort);
   }

   void createStreamClient( uint16_t serverAddress, uint8_t srcPort, uint8_t destPort, uint8_t tag){
      uint8_t i;
      int16_t fd;

      socket_addr_t localAddr;
      socket_addr_t remoteAddr;

      if(tag < 32 || tag > 126){
        return;
      }

      for(i = 0; i < 2; i++){
         if(!clients[i].used){
            break;
         }
      }

      if(i == 2){
        dbg(APP_CHANNEL, "node=%u CLIENT_TABLE_FULL\n", TOS_NODE_ID);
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

      clients[i].tag = tag;

      clients[i].started = FALSE;
      clients[i].closing = FALSE;
      clients[i].established = FALSE;
      clients[i].ioFailed = FALSE;
      clients[i].keepOpen = FALSE;
      clients[i].messageComplete = FALSE;

      clients[i].messageLength = STREAM_MESSAGE_SIZE;
      clients[i].messagesCompleted = 0;
      clients[i].bytesWritten = 0;
      clients[i].bytesRead = 0;
      clients[i].mismatches = 0;

      dbg(APP_CHANNEL, "node=%u fd=%u CLIENT_CREATED " "localPort=%u remote=%u:%u tag=%c\n", TOS_NODE_ID, fd, srcPort, serverAddress, destPort, tag);
   }

   event void CommandHandler.setTestClient(uint16_t serverAddress, uint8_t srcPort, uint8_t destPort, uint16_t transferBytes){
      createStreamClient(serverAddress, srcPort, destPort, 'A' + ((TOS_NODE_ID + srcPort) % 26));
   }


   event void CommandHandler.setStreamClient(uint16_t serverAddress, uint8_t srcPort, uint8_t destPort, uint8_t tag){
      createStreamClient(serverAddress, srcPort, destPort, tag);
   }


   event void CommandHandler.setStreamStart(uint8_t localPort){
      uint8_t i;

      for(i = 0; i < 2; i++){
         if(clients[i].used && clients[i].localPort == localPort && !clients[i].closing){
            clients[i].started = TRUE;

            dbg(APP_CHANNEL, "node=%u fd=%u STREAM_START " "localPort=%u tag=%c\n", TOS_NODE_ID, clients[i].fd, localPort, clients[i].tag);
            return;
         }
      }
   }

   event void CommandHandler.setStreamKeepOpen(uint8_t localPort){
      uint8_t i;

      for(i = 0; i < 2; i++){
         if(clients[i].used && clients[i].localPort == localPort && !clients[i].closing){
            clients[i].keepOpen = TRUE;
            dbg(APP_CHANNEL, "node=%u fd=%u KEEP_OPEN " "localPort=%u\n", TOS_NODE_ID, clients[i].fd, localPort);
            return;
          }
      }

      dbg(APP_CHANNEL, "node=%u KEEP_OPEN_FAILED port=%u\n", TOS_NODE_ID, localPort);
   }

   event void CommandHandler.setStreamSendAgain(uint8_t localPort, uint8_t tag){
      uint8_t i;  
      if(tag < 32 || tag > 126){
         return;
      }  
      for(i = 0; i < 2; i++){ 
         if(clients[i].used && clients[i].localPort == localPort && !clients[i].closing && !clients[i].ioFailed && clients[i].messageComplete && clients[i].keepOpen && call Transport.status(clients[i].fd) == SOCK_CONNECTED){   
            clients[i].tag = tag; 
            clients[i].messageLength = STREAM_SECOND_MESSAGE_SIZE;   
            clients[i].bytesWritten = 0;
            clients[i].bytesRead = 0;
            clients[i].mismatches = 0;  
            clients[i].messageComplete = FALSE;
            clients[i].started = TRUE;  
            clients[i].keepOpen = FALSE;   
            dbg(APP_CHANNEL, "node=%u fd=%u SEND_AGAIN " "port=%u tag=%c length=%u\n", TOS_NODE_ID, clients[i].fd, localPort, tag, clients[i].messageLength); 
            return;
         }
      }  
      dbg(APP_CHANNEL, "node=%u SEND_AGAIN_FAILED port=%u\n", TOS_NODE_ID, localPort);
   }

   event void CommandHandler.setClientClose(uint16_t serverAddress, uint8_t srcPort, uint8_t destPort){  
      uint8_t i;

      for(i = 0; i < 2; i++){
         if(clients[i].used && clients[i].remoteAddress == serverAddress && clients[i].localPort == srcPort && clients[i].remotePort == destPort){
            if(call Transport.close(clients[i].fd) == SUCCESS){
               clients[i].closing = TRUE;
            }
            return;
         }
      }
   }

   stream_server_t* findServerConnection(
      uint16_t remoteAddress,
      uint8_t localPort,
      uint8_t remotePort){
   
      uint8_t i;

      for(i = 0; i < 2; i++){
         if(servers[i].used && servers[i].remoteAddress == remoteAddress && servers[i].localPort == localPort && servers[i].remotePort == remotePort){
            return &servers[i];
         }
      }

      return NULL;
   }

   event void CommandHandler.setPauseReceiver(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort){
      stream_server_t* server;
      server = findServerConnection(remoteAddress, localPort,remotePort);

      if(server == NULL || server->closing){
        dbg(APP_CHANNEL, "node=%u PAUSE_FAILED " "peer=%u localPort=%u remotePort=%u\n", TOS_NODE_ID, remoteAddress, localPort, remotePort);
        return;
      }

      server->paused = TRUE;
      dbg(APP_CHANNEL, "node=%u fd=%u APP_PAUSED " "local=%u:%u remote=%u:%u\n", TOS_NODE_ID, server->fd, TOS_NODE_ID, server->localPort, server->remoteAddress, server->remotePort);
   }

   event void CommandHandler.setResumeReceiver(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort){ 
      stream_server_t* server;   
      server = findServerConnection(remoteAddress, localPort, remotePort);  
      if(server == NULL || server->closing){ 
         dbg(APP_CHANNEL, "node=%u RESUME_FAILED " "peer=%u localPort=%u remotePort=%u\n", TOS_NODE_ID, remoteAddress, localPort, remotePort); 
         return;
         }  
      server->paused = FALSE; 
      dbg(APP_CHANNEL, "node=%u fd=%u APP_RESUMED " "local=%u:%u remote=%u:%u\n", TOS_NODE_ID, server->fd, TOS_NODE_ID, server->localPort, server->remoteAddress, server->remotePort);
   }

   event void CommandHandler.setExpectTransfer(uint16_t remoteAddress, uint8_t localPort, uint8_t remotePort, uint16_t expectedBytes){
   }

   event void CommandHandler.setAppServer() {}

   event void CommandHandler.setAppClient() {}

   void serviceClient(stream_client_t* client){
      uint8_t writeBuffer[STREAM_WRITE_SIZE];
      uint8_t readBuffer[STREAM_READ_SIZE];  
      uint8_t requested;
      uint8_t i;
      uint8_t expected; 
      uint16_t remaining;  
      int16_t written;
      int16_t received;
      int16_t state; 
      if(!client->used){
         return;
      }  
      state = call Transport.status(client->fd);   

      if(state == SOCK_CONNECTED && !client->established){  
         client->established = TRUE;  
         dbg(APP_CHANNEL, "node=%u fd=%u CLIENT_ESTABLISHED " "localPort=%u remote=%u:%u tag=%c\n", TOS_NODE_ID, client->fd, client->localPort, client->remoteAddress, client->remotePort, client->tag);
      }  
      if(state == SOCK_FAILED){  
         dbg(APP_CHANNEL, "node=%u fd=%u CONNECTION_FAILED\n", TOS_NODE_ID, client->fd);   
         call Transport.close(client->fd);  
         client->used = FALSE;
         return;
      }  

      if(state == SOCK_CLOSED){  
         if(client->closing && !client->ioFailed && client->messageComplete && client->messagesCompleted > 0 && client->mismatches == 0){ 
            dbg(APP_CHANNEL, "t=%lu node=%u fd=%u STREAM_COMPLETE " "local=%u:%u remote=%u:%u " "messages=%u lastWritten=%u lastRead=%u " "mismatches=%u result=PASS\n", (unsigned long)call SocketAppTimer.getNow(), TOS_NODE_ID, client->fd, TOS_NODE_ID, client->localPort, client->remoteAddress, client->remotePort, client->messagesCompleted, client->bytesWritten, client->bytesRead, client->mismatches);
         }
         else{   
            dbg(APP_CHANNEL, "node=%u fd=%u STREAM_COMPLETE " "result=FAIL\n", TOS_NODE_ID, client->fd);
         } 
         call Transport.close(client->fd);  
         client->used = FALSE;
         return;
      }  
      if(state == SOCKET_ERR_BAD_FD){  
          dbg(APP_CHANNEL, "node=%u fd=%u CLIENT_INVALID_FD\n", TOS_NODE_ID, client->fd);   
         client->used = FALSE;
         return;
      }  
      if(state == SOCK_CLOSING){ 
         received = call Transport.read(client->fd,readBuffer,sizeof(readBuffer));  
         if(received > 0){   
            client->bytesRead += received;
            client->mismatches += received;
            client->ioFailed = TRUE;
         }
         else if(received < 0 && received != SOCKET_ERR_WOULD_BLOCK){   
            client->ioFailed = TRUE;
         } 
         return;
      }  
      if(state != SOCK_CONNECTED || client->closing){ 
         return;
      }  

      if(client->messageComplete){  
         if(!client->keepOpen){ 
            if(call Transport.close(client->fd) == SUCCESS){ 
               client->closing = TRUE;
            }   
            return;
         } 

         received = call Transport.read(client->fd, readBuffer, sizeof(readBuffer));  

         if(received != SOCKET_ERR_WOULD_BLOCK){  
            client->ioFailed = TRUE; 
            dbg(APP_CHANNEL, "node=%u fd=%u IDLE_READ_ERROR " "code=%d\n", TOS_NODE_ID, client->fd, received);  
            if(call Transport.close(client->fd) == SUCCESS){ 
               client->closing = TRUE;
            }
         } 
         return;
      }  
      if(!client->started){
         return;
      }  
      if(client->bytesWritten < client->messageLength){  
         remaining = client->messageLength - client->bytesWritten;   
         requested = remaining > STREAM_WRITE_SIZE
                     ? STREAM_WRITE_SIZE
                     : remaining;  
         for(i = 0; i < requested; i++){ 
           writeBuffer[i] = generateMessageByte(client->tag, client->bytesWritten + i, client->messageLength);
         } 
         written = call Transport.write(
             client->fd,
             writeBuffer,
             requested);  

         if(written > 0){ 
            client->bytesWritten += written;   
            dbg(APP_CHANNEL, "t=%lu node=%u fd=%u WRITE local=%u:%u remote=%u:%u tag=%c requested=%u accepted=%d total=%u\n", (unsigned long)call SocketAppTimer.getNow(), TOS_NODE_ID, client->fd, TOS_NODE_ID, client->localPort, client->remoteAddress, client->remotePort, client->tag, requested, written, client->bytesWritten);         
            if(written < requested){
               dbg(APP_CHANNEL, "t=%lu node=%u fd=%u PARTIAL_WRITE " "tag=%c requested=%u accepted=%d remaining=%u\n", (unsigned long)call SocketAppTimer.getNow(), TOS_NODE_ID, client->fd, client->tag, requested, written, requested - written);
            }
         }
         else if(written == SOCKET_ERR_WOULD_BLOCK){
            dbg(APP_CHANNEL, "t=%lu node=%u fd=%u WRITE_WOULD_BLOCK tag=%c total=%u\n", (unsigned long)call SocketAppTimer.getNow(), TOS_NODE_ID, client->fd, client->tag, client->bytesWritten);
         }
         else if(written < 0 && written != SOCKET_ERR_WOULD_BLOCK){ 
           client->ioFailed = TRUE; 
           dbg(APP_CHANNEL, "node=%u fd=%u WRITE_ERROR code=%d\n", TOS_NODE_ID, client->fd, written);   
           if(call Transport.close(client->fd) == SUCCESS){ 
               client->closing = TRUE;
            }   
            return;
         }
      }  

      received = call Transport.read(client->fd, readBuffer, sizeof(readBuffer));   
      if(received > 0){ 
         for(i = 0; i < received; i++){  
            expected = generateMessageByte(client->tag,client->bytesRead,client->messageLength); 
               if(client->bytesRead >= client->messageLength || readBuffer[i] != expected){ 
                  client->mismatches++;
               }   
              client->bytesRead++;
            } 
         dbg(APP_CHANNEL, "node=%u fd=%u ECHO_READ count=%d " "total=%u mismatches=%u\n", TOS_NODE_ID, client->fd, received, client->bytesRead, client->mismatches);
      }
      else if(received == 0 || (received < 0 && received != SOCKET_ERR_WOULD_BLOCK)){  
         client->ioFailed = TRUE;  
         dbg(APP_CHANNEL, "node=%u fd=%u READ_ERROR code=%d\n", TOS_NODE_ID, client->fd, received);   
         if(call Transport.close(client->fd) == SUCCESS){  
            client->closing = TRUE;
         } 
         return;
      }  
      if(client->bytesWritten == client->messageLength && client->bytesRead >= client->messageLength){ 
         if(client->bytesRead == client->messageLength && client->mismatches == 0 && !client->ioFailed){ 
            client->messageComplete = TRUE;
            client->messagesCompleted++;
            client->started = FALSE; 
            dbg(APP_CHANNEL, "node=%u fd=%u ECHO_OK port=%u tag=%c bytes=%u message=%u\n", TOS_NODE_ID, client->fd, client->localPort, client->tag, client->bytesRead, client->messagesCompleted);   
            if(client->keepOpen){ 
               dbg(APP_CHANNEL, "node=%u fd=%u CONNECTION_KEPT_OPEN\n", TOS_NODE_ID, client->fd);  
               return;
           }
         }
         else{   
            client->ioFailed = TRUE; 
            dbg(APP_CHANNEL, "node=%u fd=%u ECHO_FAILED " "mismatches=%u\n", TOS_NODE_ID, client->fd, client->mismatches);
         } 
         if(call Transport.close(client->fd) == SUCCESS){  
            client->closing = TRUE;
         }
      }
   }

   void serviceServer(stream_server_t* server){
      int16_t written;
      int16_t received;
      int16_t state;
      uint8_t remaining;
      uint8_t i;
      if(!server->used){
          return;
      }
      state = call Transport.status(server->fd);
      if(state == SOCK_CLOSED){
         dbg(APP_CHANNEL, "t=%lu node=%u fd=%u SERVER_COMPLETE " "local=%u:%u remote=%u:%u " "messages=%u received=%u echoed=%u " "result=%s\n", (unsigned long)call SocketAppTimer.getNow(), TOS_NODE_ID, server->fd, TOS_NODE_ID, server->localPort, server->remoteAddress, server->remotePort, server->messagesReceived, server->bytesReceived, server->bytesEchoed, (!server->ioFailed && server->bytesReceived == server->bytesEchoed && server->currentMessageLength == 0 && server->messagesReceived > 0) ? "PASS" : "FAIL");
   
         call Transport.close(server->fd);
         server->used = FALSE;
         return;
      }
      if(state == SOCKET_ERR_BAD_FD){
         dbg(APP_CHANNEL, "node=%u SERVER_INVALID_FD fd=%u\n", TOS_NODE_ID, server->fd);
         server->used = FALSE;
         return;
      }
      if(state == SOCK_FAILED){
         dbg(APP_CHANNEL, "node=%u fd=%u SERVER_FAILED\n", TOS_NODE_ID, server->fd);
         call Transport.close(server->fd);
         server->used = FALSE;
         return;
      }

      if(state == SOCK_CLOSING){
         received = call Transport.read(server->fd, server->pendingEcho, sizeof(server->pendingEcho));
         if(received > 0){
            server->bytesReceived += received;
            server->ioFailed = TRUE;
         }
         else if(received < 0 && received != SOCKET_ERR_WOULD_BLOCK){
            server->ioFailed = TRUE;
         }
         return;
      }
      if(server->pendingOffset < server->pendingLength){
         remaining = server->pendingLength - server->pendingOffset;
         written = call Transport.write(server->fd, &server->pendingEcho[server->pendingOffset], remaining);
            if(written > 0){
              server->pendingOffset += written;
              server->bytesEchoed += written;
              dbg(APP_CHANNEL, "node=%u fd=%u ECHO_WRITE accepted=%d total=%u\n", TOS_NODE_ID, server->fd, written, server->bytesEchoed);
            }
            else if(written < 0 && written != SOCKET_ERR_WOULD_BLOCK){
              server->ioFailed = TRUE;
              dbg(APP_CHANNEL, "node=%u fd=%u ECHO_WRITE_ERROR code=%d\n", TOS_NODE_ID, server->fd, written);
               if(call Transport.close(server->fd) == SUCCESS){
                  server->closing = TRUE;
               }
               return;
            }
            if(server->pendingOffset < server->pendingLength){
               return;
            }
            server->pendingLength = 0;
            server->pendingOffset = 0;
         }
      if(server->paused){
          return;
      }
      received = call Transport.read(server->fd, server->pendingEcho, sizeof(server->pendingEcho));
      if(received > 0){
         server->pendingLength = received;
         server->pendingOffset = 0;
         server->bytesReceived += received;
         dbg(APP_CHANNEL, "node=%u fd=%u READ count=%d text=", TOS_NODE_ID, server->fd, received);
         for(i = 0; i < received; i++){
            dbg_clear(APP_CHANNEL, "%c", server->pendingEcho[i]);
         }
         dbg_clear(APP_CHANNEL, "\n");

         for(i = 0; i < received; i++){
            server->currentMessageLength++;

            if(server->pendingEcho[i] == '\n'){
               server->messagesReceived++;

               dbg(APP_CHANNEL, "node=%u fd=%u MESSAGE_RECEIVED " "peer=%u:%u message=%u length=%u\n", TOS_NODE_ID, server->fd, server->remoteAddress, server->remotePort, server->messagesReceived, server->currentMessageLength);

               server->currentMessageLength = 0;
            }
         }
      }
      else if(received == 0){
         if(call Transport.close(server->fd) == SUCCESS){
            server->closing = TRUE;
         }
      }
      else if(received != SOCKET_ERR_WOULD_BLOCK){
         server->ioFailed = TRUE;
         dbg(APP_CHANNEL, "node=%u fd=%u READ_ERROR code=%d\n", TOS_NODE_ID, server->fd, received);
         if(call Transport.close(server->fd) == SUCCESS){
            server->closing = TRUE;
         }
      }
   }

   event void SocketAppTimer.fired(){
      uint8_t i;
      int16_t fd;
      socket_addr_t peerAddr;


      if(listenerFd != SOCKET_INVALID_FD){
         for(i = 0; i < 2; i++){
            if(servers[i].used){
               continue;
            }

            fd = call Transport.accept(listenerFd);

            if(fd < 0){
               break;
            }

            if(call Transport.getPeer(fd, &peerAddr) != SUCCESS){
               call Transport.close(fd);
               continue;
            }

            servers[i].used = TRUE;
            servers[i].fd = fd;

            servers[i].remoteAddress = peerAddr.addr;
            servers[i].remotePort = peerAddr.port;
            servers[i].localPort = listenerPort;

            servers[i].paused = FALSE;
            servers[i].closing = FALSE;
            servers[i].ioFailed = FALSE;

            servers[i].bytesReceived = 0;
            servers[i].bytesEchoed = 0;

            servers[i].pendingLength = 0;
            servers[i].pendingOffset = 0;

            servers[i].messagesReceived = 0;
            servers[i].currentMessageLength = 0;

            dbg(APP_CHANNEL, "t=%lu node=%u fd=%u ACCEPT " "local=%u:%u remote=%u:%u\n", (unsigned long)call SocketAppTimer.getNow(), TOS_NODE_ID, fd, TOS_NODE_ID, servers[i].localPort, servers[i].remoteAddress, servers[i].remotePort);
         }
      }

      for(i = 0; i < 2; i++){
        serviceClient(&clients[i]);
      }


      for(i = 0; i < 2; i++){
        serviceServer(&servers[i]);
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