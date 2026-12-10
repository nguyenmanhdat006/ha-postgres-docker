#!/bin/bash

# PostgreSQL HA Cluster Management Script
# This script provides utilities for managing the PostgreSQL HA cluster
# Commands that start/stop containers only act on THIS machine

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Load settings from .env
cd "$PROJECT_DIR" || exit 1
[ -f .env ] && { set -a; . ./.env; set +a; }

# Function to print colored output
print_status() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

print_header() {
    echo -e "${BLUE}========================================${NC}"
    echo -e "${BLUE} $1${NC}"
    echo -e "${BLUE}========================================${NC}"
}

# Function to find a running PostgreSQL container on this machine
local_node() {
    for node in postgres1 postgres2 postgres3; do
        if [ "$(docker inspect -f '{{.State.Running}}' "$node" 2>/dev/null)" = true ]; then
            echo "$node"
            return 0
        fi
    done
    print_error "No PostgreSQL container is running on this machine" >&2
    return 1
}

# Function to find the current leader
get_leader() {
    docker exec "$(local_node)" patronictl list -f json 2>/dev/null \
        | tr '{' '\n' | grep '"Role": "Leader"' | grep -o '"Member": "[^"]*"' | cut -d'"' -f4
}

# Function to check if a container exists on this machine
is_local() {
    docker inspect "$1" >/dev/null 2>&1
}

# Function to check cluster status
check_cluster_status() {
    print_header "Checking Cluster Status ($COMPOSE_PROFILES)"

    # Check containers on this machine
    print_status "Containers on this machine:"
    docker compose ps

    echo ""
    print_status "Patroni cluster status:"
    local node
    node=$(local_node) || return 1
    docker exec "$node" patronictl list
}

# Function to initialize the services of this machine (Patroni bootstraps automatically)
init_cluster() {
    print_header "Initializing services on this machine ($COMPOSE_PROFILES)"

    print_status "Building images..."
    docker compose build

    print_status "Starting services..."
    docker compose up -d

    print_status "Done. Check the cluster with: $0 status"
}

# Function to start the services of this machine
start_cluster() {
    print_header "Starting services on this machine ($COMPOSE_PROFILES)"

    docker compose up -d
    docker compose ps
}

# Function to stop the services of this machine (data is kept in volumes)
stop_cluster() {
    print_header "Stopping services on this machine ($COMPOSE_PROFILES)"

    docker compose down

    print_status "Services stopped. Data is kept in Docker volumes."
}

# Function to restart the services of this machine
restart_cluster() {
    stop_cluster
    sleep 5
    start_cluster
}

# Function to show logs
show_logs() {
    local service="$1"

    if [ -z "$service" ]; then
        print_status "Showing logs for all services on this machine..."
        docker compose logs -f --tail 100
    else
        print_status "Showing logs for $service..."
        docker logs -f --tail 100 "$service"
    fi
}

# Function to connect to PostgreSQL through HAProxy
connect_postgres() {
    local port="${1:-5000}"
    local user="${2:-postgres}"
    local db="${3:-postgres}"
    local host="${4:-$SERVER_A_IP}"

    print_status "Connecting to PostgreSQL via HAProxy $host:$port as $user"
    if [ "$user" = postgres ]; then
        docker exec -it -e PGPASSWORD="$PATRONI_SUPERUSER_PASSWORD" "$(local_node)" \
            psql -h "$host" -p "$port" -U "$user" -d "$db"
    else
        print_warning "You will be prompted for the password"
        docker exec -it "$(local_node)" psql -h "$host" -p "$port" -U "$user" -d "$db"
    fi
}

# Function to perform a planned switchover
switchover() {
    print_header "Planned Switchover"

    docker exec -it "$(local_node)" patronictl switchover
}

# Function to perform failover test (the leader must run on this machine)
test_failover() {
    print_header "Testing Failover"

    print_status "Current cluster status:"
    docker exec "$(local_node)" patronictl list

    local leader
    leader=$(get_leader)

    if [ -z "$leader" ]; then
        print_error "Could not identify current leader"
        return 1
    fi

    if ! is_local "$leader"; then
        print_warning "Leader $leader is not on this machine. Run this command on the server that runs $leader."
        return 1
    fi

    print_status "Stopping leader: $leader"
    docker stop "$leader"

    print_status "Waiting for failover to complete..."
    sleep 30

    print_status "New cluster status:"
    docker exec "$(local_node)" patronictl list

    print_status "Restarting stopped node: $leader"
    docker start "$leader"

    print_status "Waiting for node to rejoin cluster as replica..."
    sleep 30

    print_status "Final cluster status:"
    docker exec "$(local_node)" patronictl list
}

# Function to rebuild a replica from the leader
reinit_node() {
    local node="$1"

    [ -z "$node" ] && { print_error "Usage: $0 reinit <node>"; return 1; }
    print_header "Reinitializing $node"

    docker exec -it "$(local_node)" patronictl reinit "$PATRONI_SCOPE" "$node"
}

# Function to show or edit cluster configuration
show_config() {
    docker exec "$(local_node)" patronictl show-config
}

edit_config() {
    docker exec -it "$(local_node)" patronictl edit-config
}

# Function to show help
show_help() {
    echo "PostgreSQL HA Cluster Management Script"
    echo ""
    echo "Usage: $0 [COMMAND] [OPTIONS]"
    echo ""
    echo "Commands (this machine):"
    echo "  init                 Build images and start the services of this machine"
    echo "  start                Start the services of this machine"
    echo "  stop                 Stop the services of this machine (data is kept)"
    echo "  restart              Restart the services of this machine"
    echo "  logs [CONTAINER]     Show logs"
    echo ""
    echo "Commands (whole cluster, run on Server A or B):"
    echo "  status                       Check cluster status"
    echo "  connect [PORT] [USER] [DB] [HOST]  Connect via HAProxy (default 5000 postgres postgres SERVER_A_IP)"
    echo "  switchover                   Planned switchover to another node"
    echo "  failover                     Test failover (run on the server of the leader)"
    echo "  reinit NODE                  Rebuild a replica from the leader"
    echo "  config                       Show cluster configuration"
    echo "  edit-config                  Edit cluster configuration"
    echo "  help                         Show this help message"
    echo ""
    echo "Examples:"
    echo "  $0 init                         # First start on this machine"
    echo "  $0 status                       # Check cluster status"
    echo "  $0 logs postgres1               # Show logs for postgres1"
    echo "  $0 connect 5001                 # Connect to a replica (read-only)"
    echo "  $0 connect 5000 app appdb       # Connect as application user"
    echo "  $0 failover                     # Test failover mechanism"
}

# Main script logic
case "${1:-help}" in
    "init")
        init_cluster
        ;;
    "start")
        start_cluster
        ;;
    "stop")
        stop_cluster
        ;;
    "restart")
        restart_cluster
        ;;
    "status")
        check_cluster_status
        ;;
    "logs")
        show_logs "$2"
        ;;
    "connect")
        connect_postgres "$2" "$3" "$4" "$5"
        ;;
    "switchover")
        switchover
        ;;
    "failover")
        test_failover
        ;;
    "reinit")
        reinit_node "$2"
        ;;
    "config")
        show_config
        ;;
    "edit-config")
        edit_config
        ;;
    "help"|*)
        show_help
        ;;
esac
