CC = qcc -Vgcc_ntox86_64
CFLAGS = -Wall -Wextra -O2
SRC = src/main.c src/game.c src/rt_qnx.c

dss_server: $(SRC) src/game.h src/rt.h
	$(CC) $(CFLAGS) -o $@ $(SRC) -lsocket -lslog2

clean:
	rm -f dss_server
