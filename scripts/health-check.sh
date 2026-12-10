#!/bin/bash

# Health Check Script for PostgreSQL HA Cluster
# This script performs comprehensive health checks on all cluster components
# Run it on Server A or Server B

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Counters
TOTAL_CHECKS=0
PASSED_CHECKS=0
FAILED_CHECKS=0

# Function to run a health check
run_check() {
    local check_name="$1"
    local check_command="$2"

    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))

    printf "%-50s" "Checking $check_name..."

    if eval "$check_command" >/dev/null 2>&1; then
        echo -e "${GREEN}PASS${NC}"
        PASSED_CHECKS=$((PASSED_CHECKS + 1))
        return 0
    else
        echo -e "${RED}FAIL${NC}"
        FAILED_CHECKS=$((FAILED_CHECKS + 1))
        return 1
    fi
}

# Function to run a detailed check with output
run_detailed_check() {
    local check_name="$1"
    local check_command="$2"

    echo -e "${BLUE}$check_name:${NC}"
    eval "$check_command"
    echo ""
}

print_header() {
    echo -e "${BLUE}========================================${NC}"
    echo -e "${BLUE} $1${NC}"
    echo -e "${BLUE}========================================${NC}"
}

print_summary() {
    echo ""
    print_header "Health Check Summary"
    echo "Total Checks: $TOTAL_CHECKS"
    echo -e "Passed: ${GREEN}$PASSED_CHECKS${NC}"
    echo -e "Failed: ${RED}$FAILED_CHECKS${NC}"

    if [ $FAILED_CHECKS -eq 0 ]; then
        echo -e "${GREEN}All health checks passed!${NC}"
        return 0
    else
        echo -e "${RED}Some health checks failed. Please review the output above.${NC}"
        return 1
    fi
}

# Function to find a running container from a list
first_running() {
    for c in "$@"; do
        if [ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)" = true ]; then
            echo "$c"
            return 0
        fi
    done
    return 1
}

# Main health checks
main() {
    cd "$PROJECT_DIR" || exit 1

    # Load settings from .env
    if [ ! -f .env ]; then
        echo -e "${RED}File .env not found. Create it with: cp .env.example .env${NC}"
        exit 1
    fi
    set -a; . ./.env; set +a

    print_header "PostgreSQL HA Cluster Health Check ($COMPOSE_PROFILES)"

    # Containers expected on this machine (from COMPOSE_PROFILES)
    LOCAL_CONTAINERS=""
    for profile in ${COMPOSE_PROFILES//,/ }; do
        case "$profile" in
            server-a) LOCAL_CONTAINERS="$LOCAL_CONTAINERS etcd1 postgres1 postgres3 haproxy" ;;
            server-b) LOCAL_CONTAINERS="$LOCAL_CONTAINERS etcd2 postgres2 haproxy" ;;
            witness)  LOCAL_CONTAINERS="$LOCAL_CONTAINERS etcd3" ;;
            *) echo -e "${RED}Unknown profile in COMPOSE_PROFILES: $profile${NC}"; exit 1 ;;
        esac
    done

    # Cluster members: name, host, PostgreSQL port, REST API port
    NODES="postgres1:$SERVER_A_IP:5432:8008 postgres2:$SERVER_B_IP:5432:8008 postgres3:$SERVER_A_IP:5433:8009"
    ETCD_ENDPOINTS="http://$SERVER_A_IP:2379,http://$SERVER_B_IP:2379,http://$WITNESS_IP:2381"
    HAPROXY_SERVERS="$SERVER_A_IP $SERVER_B_IP"
    STATS_AUTH="$HAPROXY_STATS_USER:$HAPROXY_STATS_PASSWORD"

    # Check if Docker is running
    run_check "Docker daemon" "docker info"

    # Check if Docker Compose is available
    run_check "Docker Compose" "docker compose version"

    # Check if local containers are running
    for c in $LOCAL_CONTAINERS; do
        run_check "$c container (local)" "[ \"\$(docker inspect -f '{{.State.Running}}' $c)\" = true ]"
    done

    # Check etcd health (all 3 members, across machines)
    LOCAL_ETCD=$(first_running etcd1 etcd2 etcd3)
    run_check "etcd health (3 members)" "docker exec $LOCAL_ETCD etcdctl --endpoints=$ETCD_ENDPOINTS endpoint health"

    # The witness has no PostgreSQL container: stop here
    LOCAL_NODE=$(first_running postgres1 postgres2 postgres3)
    if [ -z "$LOCAL_NODE" ]; then
        echo -e "${YELLOW}No PostgreSQL container on this machine, run the full check on Server A or B${NC}"
        print_summary
        return
    fi
    PSQL="docker exec -e PGPASSWORD=$PATRONI_SUPERUSER_PASSWORD $LOCAL_NODE psql -U postgres"

    # Check Patroni REST API endpoints
    for n in $NODES; do
        IFS=: read -r name host pgport apiport <<< "$n"
        run_check "$name Patroni API ($host:$apiport)" "docker exec $LOCAL_NODE curl -fs http://$host:$apiport/health"
    done

    # Check the cluster has exactly one leader
    run_check "Exactly one leader" \
        "[ \$(docker exec $LOCAL_NODE patronictl list -f json | grep -o '\"Role\": \"Leader\"' | wc -l) -eq 1 ]"

    # Check PostgreSQL connectivity
    for n in $NODES; do
        IFS=: read -r name host pgport apiport <<< "$n"
        run_check "PostgreSQL direct to $name ($host:$pgport)" "docker exec $LOCAL_NODE pg_isready -h $host -p $pgport"
    done

    # Check both HAProxy instances route to the right nodes
    for h in $HAPROXY_SERVERS; do
        run_check "HAProxy $h:5000 goes to primary" "[ \"\$($PSQL -h $h -p 5000 -Atc 'select pg_is_in_recovery()')\" = f ]"
        run_check "HAProxy $h:5001 goes to a replica" "[ \"\$($PSQL -h $h -p 5001 -Atc 'select pg_is_in_recovery()')\" = t ]"
        run_check "HAProxy $h:7000 stats page" "docker exec $LOCAL_NODE curl -fs -u '$STATS_AUTH' http://$h:7000/"
    done

    echo ""
    print_header "Detailed Status Information"

    # Show detailed Patroni cluster status
    run_detailed_check "Patroni Cluster Status" "docker exec $LOCAL_NODE patronictl list"

    # Show etcd cluster status
    run_detailed_check "etcd Members" "docker exec $LOCAL_ETCD etcdctl --endpoints=$ETCD_ENDPOINTS endpoint status -w table"

    # Show PostgreSQL replication status on the leader
    run_detailed_check "PostgreSQL Replication Status (leader)" \
        "$PSQL -h $SERVER_A_IP -p 5000 -c 'SELECT application_name, client_addr, state, sync_state FROM pg_stat_replication;'"

    # Show HAProxy backend status on both servers (proxy, server, status)
    for h in $HAPROXY_SERVERS; do
        run_detailed_check "HAProxy Backend Status ($h)" "
            docker exec $LOCAL_NODE curl -s -u '$STATS_AUTH' 'http://$h:7000/;csv' | grep '^postgres_.*,postgres' | cut -d, -f1,2,18 || echo \"HAProxy stats not available\"
        "
    done

    print_summary
}

# Run the health checks
main "$@"
