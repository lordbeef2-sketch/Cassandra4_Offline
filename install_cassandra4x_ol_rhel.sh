#!/bin/bash
CASSANDRA_VER=4.1.5  #Specify Cassandra version to install.
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_DIR="$SCRIPT_DIR/packages"
WORK_DIR="$(mktemp -d /tmp/cassandra-offline-install.XXXXXX)"
trap 'rm -rf "$WORK_DIR"' EXIT

# Package Downloads
CASSANDRA_JAVA_PKG=java-11-openjdk  #Default Java used by Cassandra

# Configure bundled Cassandra package names based on version specified.
C8_PKG_NAME="cassandra-$CASSANDRA_VER-1.noarch.rpm"
C8_TOOLS_NAME="cassandra-tools-$CASSANDRA_VER-1.noarch.rpm"
CASSANDRA_PKG_PATH="$PACKAGE_DIR/$C8_PKG_NAME"
CASSANDRA_TOOLS_PATH="$PACKAGE_DIR/$C8_TOOLS_NAME"

if [ ! -f "$CASSANDRA_PKG_PATH" ] || [ ! -f "$CASSANDRA_TOOLS_PATH" ]; then
	echo "Bundled Cassandra RPMs were not found in $PACKAGE_DIR"
	echo "Expected files:"
	echo "  $CASSANDRA_PKG_PATH"
	echo "  $CASSANDRA_TOOLS_PATH"
	exit 1
fi
echo "Cassandra core package: $CASSANDRA_PKG_PATH"
echo "Cassandra tools package: $CASSANDRA_TOOLS_PATH"
echo
if [ "$EUID" -ne 0 ];then
	echo "Please run as root or sudo."
	exit 1
fi
# Check if current installation exists.
if type -p cassandra > /dev/null; then
	echo "Cassandra $(cassandra -v) installation found. Please uninstall before proceeding with new installation."
	exit 1
fi
# Obtain OS information using either lsb_release or /etc/os-release
if ( type lsb_release &> /dev/null ); then
	OS=$(lsb_release -is)
	if [[ $OS =~ "RedHat" ]]; then OS="rhel"; fi
	if [[ $OS =~ "Oracle" ]]; then OS="ol"; fi
	OS_V=$(lsb_release -rs | cut -f1 -d.)
elif [ -f /etc/os-release ]; then
	source /etc/os-release
	OS=$ID
	OS_V=$(echo $VERSION_ID | cut -f1 -d.)
else
	echo "Installation Exited: Unable to obtain OS information."
	OS="Unknown OS"
fi
# Set package manager
if type -p dnf  > /dev/null; then
	PKG_EXE="dnf -y"
elif type -p yum > /dev/null; then
	PKG_EXE="yum -y"
else
	echo "Package manager dnf/yum not found. Consider using rpm command for manual installation."
	exit 1
fi

# Proceed with installation steps if validation checks pass.

	echo "========================================================"
	echo "Installing Apache Cassandra $CASSANDRA_VER for $OS $OS_V"
	echo "========================================================"
	echo "Removing Datastax Community Edition"
	$PKG_EXE remove datastax-agent  &> /dev/null
	$PKG_EXE remove opscenter  &> /dev/null
	rm -f /etc/yum.repos.d/datastax.repo  &> /dev/null
	echo "Removing old Cassandra repos"
	rm -f /etc/yum.repos.d/cassandra.repo &> /dev/null

	#Install Java for Cassandra and set installed version as default system Java.
	echo "============================================="
	echo "Installing Java 11 and Setting System Default"
	echo "============================================="
	if ! type -p java > /dev/null || ! java -version 2>&1 | grep -q '"11\.'; then
		$PKG_EXE install -q $CASSANDRA_JAVA_PKG
		alternatives --set java $(grep "java-11" /var/lib/alternatives/java | grep -o -P '(?<=@).*(?=@)')
	else
		echo "Java 11 already available."
	fi
	
	#Install Cassandra RPM packages.
	$PKG_EXE --nogpgcheck install "$CASSANDRA_PKG_PATH"
	$PKG_EXE --nogpgcheck install "$CASSANDRA_TOOLS_PATH"
# Verify installation. Exit if Cassandra installation is not found.
if type -p cassandra > /dev/null; then
	echo "Cassandra $(cassandra -v) base installation verified."
else
	echo && echo "Installation was not successful. Please look for issues in output above."
	exit 1
fi

FWSTATUS="$(systemctl is-active firewalld.service)"
if [ "${FWSTATUS}" = "active" ]; then
echo "======================="
echo "Configuring firewall"
echo "======================="
FWZONE=$(firewall-cmd --get-default-zone)
echo "Discovered firewall zone $FWZONE"
cat <<EOF > /etc/firewalld/services/cassandra.xml
<?xml version="1.0" encoding="utf-8"?>
<service version="1.0">
    <short>cassandra</short>
    <description>cassandra</description>
    <port port="7000" protocol="tcp"/>
    <port port="7001" protocol="tcp"/>
    <port port="9042" protocol="tcp"/>
    <port port="9142" protocol="tcp"/>
</service>
EOF
sleep 10
firewall-cmd --zone=$FWZONE --add-service=cassandra --permanent
firewall-cmd --reload
#This firewalld service will overwrite previous configurations. Use example below to remove custom settings.
#firewall-cmd --zone=$FWZONE --remove-port=9160/tcp --permanent  &> /dev/null
else
echo "======================="
echo "Firewall is not running - skipping firewall configuration"
echo "======================="
fi
echo "====================================================="
echo "Changing ownership of data and commit log directories"
echo "====================================================="
mkdir /data &> /dev/null
mkdir /logs &> /dev/null
chown cassandra:cassandra /data &> /dev/null
chown cassandra:cassandra /logs &> /dev/null
echo "====================================================="
echo "Making configuration file changes"
echo "====================================================="
IP_ADDRESS=$(ip route get 1 | sed 's/^.*src \([^ ]*\).*$/\1/;q')
if [ -z "$IP_ADDRESS" ]; then IP_ADDRESS=localhost; fi   # Revert to localhost if IP address is not found.
C8_CONF_PATH=/etc/cassandra/default.conf
\cp -f $C8_CONF_PATH/cassandra.yaml $C8_CONF_PATH/cassandra.yaml.backup
\cp -f $C8_CONF_PATH/cassandra.yaml $WORK_DIR/cassandra.yaml.template
sed -i "s/- seeds: \"127.0.0.1/- seeds: \"$IP_ADDRESS/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/listen_address:.*/listen_address: $IP_ADDRESS/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/# broadcast_rpc_address:.*/broadcast_rpc_address: $IP_ADDRESS/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/broadcast_rpc_address:.*/broadcast_rpc_address: $IP_ADDRESS/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/# commitlog_total_space:.*/commitlog_total_space: 8192MiB/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/commitlog_total_space:.*/commitlog_total_space: 8192MiB/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/^rpc_address:.*/rpc_address: 0.0.0.0/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/commitlog_segment_size:.*/commitlog_segment_size: 192MiB/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/read_request_timeout:.*/read_request_timeout: 1800000ms/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/range_request_timeout:.*/range_request_timeout: 1800000ms/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/^write_request_timeout:.*/write_request_timeout: 1800000ms/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/cas_contention_timeout:.*/cas_contention_timeout: 1000ms/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/truncate_request_timeout:.*/truncate_request_timeout: 1800000ms/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/request_timeout:.*/request_timeout: 1800000ms/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/batch_size_warn_threshold:.*/batch_size_warn_threshold: 3000KiB/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/batch_size_fail_threshold:.*/batch_size_fail_threshold: 5000KiB/g" $WORK_DIR/cassandra.yaml.template
sed -i '/data_file_directories:.*/!b;n;c\ \ \ \ - \/data\/data' $WORK_DIR/cassandra.yaml.template
sed -i "s/hints_directory:.*/hints_directory: \/data\/hints/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/commitlog_directory:.*/commitlog_directory: \/logs\/commitlog/g" $WORK_DIR/cassandra.yaml.template
sed -i "s/saved_caches_directory:.*/saved_caches_directory: \/data\/saved_caches/g" $WORK_DIR/cassandra.yaml.template
\cp -fR $WORK_DIR/cassandra.yaml.template $C8_CONF_PATH/cassandra.yaml
#Obtain server CPU count
NPROCS=$(nproc)
#Modify jvm11-server.options for Cassandra 4
\cp -f $C8_CONF_PATH/jvm11-server.options $C8_CONF_PATH/jvm11-server.options.backup
\cp -f $C8_CONF_PATH/jvm11-server.options $WORK_DIR/jvm11-server.options.template
sed -i "s/-XX:+UseConcMarkSweepGC/#-XX:+UseConcMarkSweepGC/g" $WORK_DIR/jvm11-server.options.template
sed -i "s/-XX:+CMSParallelRemarkEnabled/#-XX:+CMSParallelRemarkEnabled/g" $WORK_DIR/jvm11-server.options.template
sed -i "s/-XX:SurvivorRatio=8/#-XX:SurvivorRatio=8/g" $WORK_DIR/jvm11-server.options.template
sed -i "s/-XX:MaxTenuringThreshold=1/#-XX:MaxTenuringThreshold=1/g" $WORK_DIR/jvm11-server.options.template
sed -i "s/-XX:CMSInitiatingOccupancyFraction=75/#-XX:CMSInitiatingOccupancyFraction=75/g" $WORK_DIR/jvm11-server.options.template
sed -i "s/-XX:+UseCMSInitiatingOccupancyOnly/#-XX:+UseCMSInitiatingOccupancyOnly/g" $WORK_DIR/jvm11-server.options.template
sed -i "s/-XX:CMSWaitDuration=10000/#-XX:CMSWaitDuration=10000/g" $WORK_DIR/jvm11-server.options.template
sed -i "s/-XX:+CMSParallelInitialMarkEnabled/#-XX:+CMSParallelInitialMarkEnabled/g" $WORK_DIR/jvm11-server.options.template
sed -i "s/-XX:+CMSEdenChunksRecordAlways/#-XX:+CMSEdenChunksRecordAlways/g" $WORK_DIR/jvm11-server.options.template
sed -i "s/-XX:+CMSClassUnloadingEnabled/#-XX:+CMSClassUnloadingEnabled/g" $WORK_DIR/jvm11-server.options.template
sed -i "s/#-XX:+UseG1GC/-XX:+UseG1GC/g" $WORK_DIR/jvm11-server.options.template
sed -i "s/#-XX:MaxGCPauseMillis=300/-XX:MaxGCPauseMillis=300/g" $WORK_DIR/jvm11-server.options.template
sed -i "s/#-XX:ParallelGCThreads=16/-XX:ParallelGCThreads=$NPROCS/g" $WORK_DIR/jvm11-server.options.template
sed -i "s/#-XX:ConcGCThreads=16/-XX:ConcGCThreads=$NPROCS/g" $WORK_DIR/jvm11-server.options.template
\cp -fR $WORK_DIR/jvm11-server.options.template $C8_CONF_PATH/jvm11-server.options
#Modify jvm8-server.options for Cassandra 4
\cp -f $C8_CONF_PATH/jvm8-server.options $C8_CONF_PATH/jvm8-server.options.backup
\cp -f $C8_CONF_PATH/jvm8-server.options $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+UseParNewGC/#-XX:+UseParNewGC/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+UseConcMarkSweepGC/#-XX:+UseConcMarkSweepGC/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+CMSParallelRemarkEnabled/#-XX:+CMSParallelRemarkEnabled/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:SurvivorRatio=8/#-XX:SurvivorRatio=8/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:MaxTenuringThreshold=1/#-XX:MaxTenuringThreshold=1/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:CMSInitiatingOccupancyFraction=75/#-XX:CMSInitiatingOccupancyFraction=75/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+UseCMSInitiatingOccupancyOnly/#-XX:+UseCMSInitiatingOccupancyOnly/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:CMSWaitDuration=10000/#-XX:CMSWaitDuration=10000/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+CMSParallelInitialMarkEnabled/#-XX:+CMSParallelInitialMarkEnabled/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+CMSEdenChunksRecordAlways/#-XX:+CMSEdenChunksRecordAlways/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+CMSClassUnloadingEnabled/#-XX:+CMSClassUnloadingEnabled/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/#-XX:+UseG1GC/-XX:+UseG1GC/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/#-XX:MaxGCPauseMillis=300/-XX:MaxGCPauseMillis=300/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/#-XX:ParallelGCThreads=16/-XX:ParallelGCThreads=$NPROCS/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/#-XX:ConcGCThreads=16/-XX:ConcGCThreads=$NPROCS/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+PrintGCDetails/#-XX:+PrintGCDetails/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+PrintGCDateStamps/#-XX:+PrintGCDateStamps/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+PrintHeapAtGC/#-XX:+PrintHeapAtGC/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+PrintTenuringDistribution/#-XX:+PrintTenuringDistribution/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+PrintGCApplicationStoppedTime/#-XX:+PrintGCApplicationStoppedTime/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+PrintPromotionFailure/#-XX:+PrintPromotionFailure/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:+UseGCLogFileRotation/#-XX:+UseGCLogFileRotation/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:NumberOfGCLogFiles=10/#-XX:NumberOfGCLogFiles=10/g" $WORK_DIR/jvm8-server.options.template
sed -i "s/-XX:GCLogFileSize=10M/#-XX:GCLogFileSize=10M/g" $WORK_DIR/jvm8-server.options.template
\cp -fR $WORK_DIR/jvm8-server.options.template $C8_CONF_PATH/jvm8-server.options
#Modify logback.xml
\cp -f $C8_CONF_PATH/logback.xml $C8_CONF_PATH/logback.xml.backup
\cp -f $C8_CONF_PATH/logback.xml $WORK_DIR/logback.xml.template
sed -i '/ref="ASYNCDEBUGLOG"/c\\    <!-- <appender-ref ref="ASYNCDEBUGLOG" /> -->' $WORK_DIR/logback.xml.template
\cp -fR $WORK_DIR/logback.xml.template $C8_CONF_PATH/logback.xml

# Create service file for Cassandra and enable
cat << EOF > /etc/systemd/system/cassandra.service
[Unit]
Description=Apache Cassandra
After=network.target

[Service]
PIDFile=/var/run/cassandra/cassandra.pid
User=cassandra
Group=cassandra
ExecStart=/usr/sbin/cassandra -f -p /var/run/cassandra/cassandra.pid
Restart=always
LimitNOFILE=100000
LimitMEMLOCK=infinity
LimitNPROC=32768

[Install]
WantedBy=multi-user.target
EOF
sleep 5
systemctl daemon-reload
systemctl enable cassandra
echo
echo "Cassandra installation completed."
echo
# Check system environment for potential startup and performance issues.
if [[ ! $(lsblk -l | grep /data) ]]; then
	echo "Cassandra storage requirement exception: /data is not mounted on separate disk."
fi
if [[ ! $(lsblk -l | grep /logs) ]]; then
	echo "Cassandra storage requirement excpetion: /logs is not mounted on separate disk."
fi
if [[ $(swapon -s) ]]; then
	echo "Cassandra storage requirement exception: Swap is active. Turn off for better performance."
fi
if [[ $(findmnt /tmp | grep noexec) ]]; then
	echo "Potential system exception: /tmp is mounted with noexec. Cassandra service may not be able to start. See FAQ documentation for solution."
fi
if type selinuxenabled > /dev/null; then
	selinuxenabled
	if [ $? -eq 1 ]; then
		if [[ $(findmnt /dev/shm | grep noexec) ]]; then
			echo "Potential system exception: /dev/shm is mounted with noexec. Cassandra service may not start when SELinux is enabled. Remount with exec."
		fi
	fi
fi
echo "All system checks completed."

