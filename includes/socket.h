#ifndef __SOCKET_H__
#define __SOCKET_H__

enum{
    MAX_NUM_OF_SOCKETS = 10,
    ROOT_SOCKET_ADDR = 255,
    ROOT_SOCKET_PORT = 255,
    SOCKET_BUFFER_SIZE = 128,
};

enum socket_state{
    CLOSED,
    LISTEN,
    ESTABLISHED,
    SYN_SENT,
    SYN_RCVD,
};


typedef nx_uint8_t nx_socket_port_t;
typedef uint8_t socket_port_t;

// socket_addr_t is a simplified version of an IP connection.
typedef nx_struct socket_addr_t{
    nx_socket_port_t port;
    nx_uint16_t addr;
}socket_addr_t;


// File descripter id. Each id is associated with a socket_store_t
typedef uint8_t socket_t;

// State of a socket. 
typedef struct socket_store_t{
    uint8_t flag;
    enum socket_state state;
    socket_port_t src;
    socket_addr_t dest;

    // This is the sender portion.
    uint8_t sendBuff[SOCKET_BUFFER_SIZE];
    uint8_t lastWritten;
    uint8_t lastAck;
    uint8_t lastSent;

    // This is the receiver portion
    uint8_t rcvdBuff[SOCKET_BUFFER_SIZE];
    uint8_t lastRead;
    uint8_t lastRcvd;
    uint8_t nextExpected;

    uint16_t RTT;
    uint8_t effectiveWindow;
}socket_store_t;

// Project 4 socket return codes.
enum {
    SOCKET_INVALID_FD = 0,
    SOCKET_ERR_WOULD_BLOCK = -1,
    SOCKET_ERR_BAD_FD = -2,
    SOCKET_ERR_BAD_STATE = -3,
    SOCKET_ERR_ADDRESS = -4,
    SOCKET_ERR_ADDRESS_IN_USE = -5,
    SOCKET_ERR_NO_RESOURCES = -6,
    SOCKET_ERR_CONNECTION = -7
};

// Project 4 descriptor states.
enum {
    SOCK_FREE = 0,
    SOCK_ALLOCATED,
    SOCK_BOUND,
    SOCK_LISTENING,
    SOCK_CONNECTING,
    SOCK_HANDSHAKING,
    SOCK_READY,
    SOCK_CONNECTED,
    SOCK_CLOSING,
    SOCK_FAILED,
    SOCK_CLOSED
};

// Lightweight descriptor referencing a transport connection.
typedef struct socket_descriptor {
    uint8_t state;
    uint8_t localPort;
    uint16_t remoteAddress;
    uint8_t remotePort;
    socket_t listenerFd;
    uint8_t backlog;
    uint8_t peerClosed;
    bool transportReleased;
    bool autoRelease;
} socket_descriptor_t;

#endif
