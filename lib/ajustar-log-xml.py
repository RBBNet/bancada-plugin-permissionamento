"""Ajusta o log.xml do start-network para as evidências da bancada.

Uso: python3 ajustar-log-xml.py <log.xml>
Console e besu_info.log passam a incluir WARN; besu_bancada.log reúne ERROR..DEBUG com logger e thread;
besu_permissionamento.log grava TRACE dos pacotes de permissionamento (nativo e plugin).
"""
import sys
p = sys.argv[1]; s = open(p).read(); orig = s
s = s.replace('<Console name="infoConsole" target="SYSTEM_OUT">\n            <LevelRangeFilter minLevel="INFO" maxLevel="INFO"',
              '<Console name="infoConsole" target="SYSTEM_OUT">\n            <LevelRangeFilter minLevel="WARN" maxLevel="INFO"')
s = s.replace('_info/app-%d{MM-dd-yyyy}-%i.log">\n            <LevelRangeFilter minLevel="INFO" maxLevel="INFO"',
              '_info/app-%d{MM-dd-yyyy}-%i.log">\n            <LevelRangeFilter minLevel="WARN" maxLevel="INFO"')
extra = '''
        <RollingFile name="bancadaLog" fileName="${LOG_BASE_PATH}/besu_bancada.log" filePattern="${LOG_BASE_PATH}/bancada/app-%d{MM-dd-yyyy}-%i.log">
            <LevelRangeFilter minLevel="ERROR" maxLevel="DEBUG" onMatch="ACCEPT" onMismatch="DENY" />
            <PatternLayout pattern="%d{yyyy-MM-dd'T'HH:mm:ss.SSSZ} %-5p [%t] %c{1} - %m%n" />
            <Policies><SizeBasedTriggeringPolicy size="50 MB" /></Policies>
            <DefaultRolloverStrategy max="50" />
        </RollingFile>

    </Appenders>'''
extra = extra.replace('\n    </Appenders>', '''
        <File name="permissionamentoLog" fileName="${LOG_BASE_PATH}/besu_permissionamento.log">
            <PatternLayout pattern="%d{yyyy-MM-dd'T'HH:mm:ss.SSSZ} %-5p [%t] %c{1} - %m%n" />
        </File>

    </Appenders>''')
s = s.replace('\n    </Appenders>', extra, 1)
s = s.replace('    </Loggers>', '''        <Logger name="org.hyperledger.besu.ethereum.permissioning" level="trace" additivity="true">
            <AppenderRef ref="permissionamentoLog" />
        </Logger>
        <Logger name="org.hyperledger.besu.plugin.permissioning" level="trace" additivity="true">
            <AppenderRef ref="permissionamentoLog" />
        </Logger>
    </Loggers>''', 1)
s = s.replace('<AppenderRef ref="debugLog" />', '<AppenderRef ref="debugLog" />\n            <AppenderRef ref="bancadaLog" />')
assert s.count('minLevel="WARN" maxLevel="INFO"') == 2 and 'bancadaLog' in s and s.count('permissionamentoLog') == 3, "log.xml com formato inesperado"
open(p, 'w').write(s)
