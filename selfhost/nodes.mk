# The nodes: every machine besides the hive (prep-ml) that update-all loads in, by ssh alias.
# The one list of them. Their LAN addresses come from ~/.ssh/config (ssh -G <node>), so no
# other file lists them by hand: the bridge's BRIDGE_LAN_ALLOW (browser-stack/browser.mk) and
# the gateway's clients (BROWSER_STACK_MACS, vault.mk) add every node here to what they list.
# Included from selfhost/hive.mk, selfhost/vault.mk and browser-stack/browser.mk.
ifndef NODES_MK_INCLUDED
NODES_MK_INCLUDED := 1
NODES ?= prep-air prep-max
# A node's LAN address: the HostName its ssh alias resolves to (an IPv4 only; else nothing).
node_ip = $(shell ssh -G $(1) 2>/dev/null | awk '/^hostname /{print $$2}' | grep -E '^[0-9]+(\.[0-9]+){3}$$')
NODE_IPS := $(strip $(foreach n,$(NODES),$(call node_ip,$(n))))
# name=ip for every node whose alias resolves, as the gateway's client list spells it.
NODE_PAIRS := $(strip $(foreach n,$(NODES),$(if $(call node_ip,$(n)),$(n)=$(call node_ip,$(n)))))
nodes_comma := ,
nodes_empty :=
nodes_space := $(nodes_empty) $(nodes_empty)
# $(call nodes_join,a b c) -> a,b,c
nodes_join = $(subst $(nodes_space),$(nodes_comma),$(strip $(1)))
endif
