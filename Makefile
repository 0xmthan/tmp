tmp: $(wildcard *.go) go.mod
	go build -o tmp .

.PHONY: clean
clean:
	rm -f tmp
