CC = qcc -Vgcc_ntox86_64
CFLAGS = -Wall -Wextra -O2
SRC = server/main.c server/game.c server/rt_qnx.c

tide_server: $(SRC) server/game.h server/rt.h
	$(CC) $(CFLAGS) -o $@ $(SRC) -lsocket -lslog2

clean:
	rm -f tide_server
