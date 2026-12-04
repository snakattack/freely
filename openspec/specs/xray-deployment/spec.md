# Xray Deployment Specification

## Purpose

Первоначальное развертывание строго поддерживаемой версии Xray Core на управляемом Linux-сервере через проверенную SSH-сессию, с обнаружением существующей установки и фактической проверкой результата.

## Requirements

### Requirement: Строго поддерживаемая версия
Freely SHALL определять единственную текущую поддерживаемую server Xray version `v26.3.27` в коде и использовать официальный `https://github.com/XTLS/Xray-install/raw/main/install-release.sh` с явным `install --version v26.3.27`. Выбор latest, GitHub Releases API, beta/release channels и автоматическое обновление SHALL отсутствовать.

#### Scenario: Первоначальная установка
- **WHEN** на поддерживаемом Linux-сервере достоверно отсутствует Xray и вызывающий код запускает deployment с имеющимися root/sudo правами
- **THEN** выполняется официальный installer с зафиксированной версией, без определения более новой версии

### Requirement: Обнаружение и идемпотентность
Deployment SHALL сначала проверять наличие Xray executable и фактическую версию через Xray CLI. Отсутствие SHALL отличаться от ошибки команды, неработающего executable и нераспознаваемой версии. Совпадающая версия SHALL возвращать already-installed без installer, записи config или других изменений.

#### Scenario: Xray отсутствует
- **WHEN** executable достоверно не найден
- **THEN** deployment допускает первоначальную установку

#### Scenario: Поддерживаемая версия уже установлена
- **WHEN** CLI подтверждает `v26.3.27`, включая вывод версии без префикса v
- **THEN** повторный deployment успешно возвращает already-installed и ничего не изменяет

#### Scenario: Неопределённое состояние
- **WHEN** проверка существующей установки завершается ошибкой или версию нельзя достоверно разобрать
- **THEN** deployment возвращает понятную ошибку и не устанавливает Xray поверх неизвестной установки

### Requirement: Другая установленная версия сохраняется
Если CLI показывает другую установленную версию, deployment SHALL возвращать structured mismatch с installed version и required version без upgrade/downgrade, installer или изменения конфигурации. Проверки перед privileged установкой SHALL предотвращать изменение появившейся существующей установки во время deployment.

#### Scenario: Отличающаяся версия
- **WHEN** обнаружен Xray версии, отличной от `v26.3.27`
- **THEN** вызывающий код получает installed/required versions и mismatch, установка не изменяется

### Requirement: Фактическая проверка результата
Installer exit0 SHALL не быть достаточным успехом. После установки deployment SHALL проверить доступность executable и фактическую версию Xray CLI. Installed success SHALL возвращаться только при подтверждённой ожидаемой версии.

#### Scenario: Установка подтверждена
- **WHEN** installer завершился успешно и CLI подтвердил `v26.3.27`
- **THEN** deployment возвращает installed с фактической установленной и требуемой версиями

#### Scenario: Executable отсутствует после installer
- **WHEN** installer вернул успех, но executable недоступен
- **THEN** возвращается executable-unavailable ошибка без false success

#### Scenario: Неверная версия после installer
- **WHEN** installer вернул успех, но CLI показал другую версию
- **THEN** возвращается ошибка проверки версии с фактической и ожидаемой версиями, без повторной установки

### Requirement: Различимые ошибки и диагностика
Deployment SHALL различать SSH command failure, installer download failure, unsuccessful installer exit, unavailable executable after installation и installed-version mismatch. Необходимый stderr SHALL оставаться доступным инфраструктурному вызывающему коду в ограниченной диагностике; credentials SHALL не попадать в обычные logs, UI/state, command args/env или exception string. Timeout, signal, disconnect, output overflow и missing exit status SHALL не считаться успехом и не запускать автоматический retry.

#### Scenario: Загрузка installer не удалась
- **WHEN** загрузка installer не завершилась успешно
- **THEN** installer не исполняется, возвращается download error с доступной диагностикой

#### Scenario: Installer завершился неуспешно
- **WHEN** installer возвращает unsuccessful exit
- **THEN** возвращается installer error с диагностикой без false success и автоматического retry

#### Scenario: SSH результат не подтверждён
- **WHEN** command отклонена, превышает deadline/output bound, получает signal либо session теряется без достоверного exit status
- **THEN** возвращается SSH failure с честным неопределённым исходом отправленной операции и bounded cleanup

### Requirement: Существующие SSH и privilege boundaries
Deployment SHALL использовать существующую verified authenticated SSH session через нейтральную command capability, сохраняя host-key/auth и bounded lifecycle guarantees. Xray details SHALL оставаться отдельной инфраструктурной возможностью вне общего server-management domain. Команды SHALL быть fixed без пользовательской shell interpolation, не использовать PTY/interactive privilege prompts, не изменять sudoers/права и не создавать новую SSH/auth систему. Concurrent operations и late channel completion SHALL не обходить cleanup/session boundaries. Если используется sudo password, он SHALL быть transient, валидироваться до commands, передаваться через stdin без flush race и очищаться после действия.

#### Scenario: Неверифицированная или закрытая session
- **WHEN** session не прошла verification/authentication, закрыта либо конкурирующая операция запрещает запуск
- **THEN** deployment не отправляет installation command

#### Scenario: Отмена и поздний channel
- **WHEN** deadline/disconnect завершается раньше создания или завершения channel
- **THEN** local channel/resources освобождаются bounded, поздний результат не запускает следующий этап; remote cancellation после submission не заявляется без доказательств

### Requirement: Только первоначальное развертывание
Deployment SHALL не создавать inbound/outbound, VPN protocols, keys, application-managed Xray config, update/rollback/release infrastructure или UI. Стандартные initial файлы/service официального installer допустимы. Real privileged verification SHALL выполняться только на явно разрешённой disposable test VM/server, без host infrastructure или privilege изменений и без нового сложного VM/E2E механизма.

#### Scenario: Ограниченный scope
- **WHEN** initial deployment завершён
- **THEN** результат ограничен verified установленным Xray; дальнейшая конфигурация и управление отсутствуют
