# Xray Management Specification

## Purpose

Пользователь видит фактическое наличие и версию Xray на странице управляемого сервера и запускает первоначальную установку либо подтверждённое удаление через текущую проверенную SSH-сессию.

## Requirements

### Requirement: Фактическая информация о Xray
Страница SHALL автоматически однократно проверять наличие и CLI version после подключения новой live SSH session, показывать installed/version либо not-installed в карточке информации. Проверка SHALL быть read-only, без sudo secret, polling или автоматической установки. Неопределённое состояние SHALL отличаться от отсутствия. Disconnect/revision/уход SHALL инвалидировать сведения; theme/locale rebuild SHALL не повторять команду. Пользователь SHALL обновлять эти сведения через общее действие «Обновить данные сервера» вместе с ОС; отдельная Xray refresh кнопка SHALL отсутствовать.

#### Scenario: Успешное обнаружение
- **WHEN** SSH session подключена и CLI показывает установленный Xray
- **THEN** информация показывает фактическую версию; отсутствие подтверждённого executable показывает not-installed

#### Scenario: Проверка не удалась
- **WHEN** CLI/SSH не позволяют достоверно определить установку
- **THEN** показывается безопасная локализованная ошибка, не утверждается отсутствие и установка не запускается автоматически

### Requirement: Установка со страницы сервера
Установка SHALL быть доступна после подтверждённого отсутствия Xray в current connected session. Подтверждение SHALL называть сервер и единственную поддерживаемую версию. Действие SHALL использовать existing pinned deployment и фактическую post-install CLI verification; already-installed/mismatch SHALL не вызывать upgrade/downgrade. Pending actions SHALL исключать повторную отправку и reboot/edit/delete, сохраняя возможность disconnect/back. На всё время pending install, включая preparation/download и CLI verification, UI SHALL явно показывать локализованное состояние установки рядом с действием и заметный indeterminate semantic progress в palette приложения. Проценты и этапы без фактических данных SHALL не выдумываться. Установка SHALL не отображаться как завершённая до фактической проверки версии; после failure SHALL показываться безопасный результат, включая честный unknown outcome при неподтверждённой mutation.

#### Scenario: Подтверждённая установка
- **WHEN** пользователь подтверждает первоначальную установку на подключённом сервере
- **THEN** deployment устанавливает поддерживаемую версию и информация обновляется только по фактически подтверждённому результату

#### Scenario: Отмена либо новая существующая версия
- **WHEN** confirmation отменён либо до установки появилась существующая версия
- **THEN** отмена не читает sudo secret/не отправляет mutation; существующая версия не обновляется автоматически

#### Scenario: Видимая длительная установка
- **WHEN** подтверждённая установка ещё выполняется
- **THEN** действие показывает состояние «Установка Xray…» и индикатор до verified completion либо failure; повторная установка и конфликтующие actions недоступны, disconnect/back доступны

### Requirement: Подтверждённое безопасное удаление
Удаление SHALL требовать confirmation с именем сервера и фактической версией, предупреждать об остановке Xray, недоступности его подключений и сохранении config/logs/managed metadata. Оно SHALL использовать official installer remove без purge, только для обнаруженной стандартной установки; другая/custom/unknown установка SHALL не удаляться произвольными командами. Несовпадение актуальной версии с подтверждённой SHALL давать отказ до mutation. После successful installer SHALL проверяться фактическое отсутствие executable; nonzero/missing confirmation SHALL не давать false success. Повторное удаление при отсутствии SHALL быть no-op, автоматический retry SHALL отсутствовать. После confirmed удаления managed live status SHALL инвалидироваться; их credentials/config SHALL не удаляться и не пересоздаваться автоматически.

#### Scenario: Удаление подтверждено
- **WHEN** пользователь подтверждает удаление обнаруженной стандартной установки неизменённой версии
- **THEN** официальный remove останавливает/удаляет standard runtime/service без purge, успех подтверждается отсутствием executable, а managed records сохраняются с unavailable статусом

#### Scenario: Installation changed или unsupported layout
- **WHEN** обнаружена другая версия, неизвестное состояние либо executable вне стандартной установки
- **THEN** destructive installer не запускается и UI показывает безопасный отказ

#### Scenario: Удаление не подтверждено фактически
- **WHEN** installer ошибся или executable всё ещё обнаруживается после него
- **THEN** UI не заявляет успешное удаление и операция не повторяется автоматически

### Requirement: Session и privilege boundaries
Все действия SHALL использовать existing verified SSH через нейтральный guarded command bridge, без Xray details в общем server domain. Перед каждым dispatch SHALL проверяться current session/generation, server id/revision/endpoint и актуальный trust pin; после awaits SHALL проверяться жизненный цикл. Reboot, Core install/remove, managed create/apply и competing remote операции SHALL быть взаимно исключены. Saved sudo password SHALL читаться только после подтверждения privileged action; override SHALL оставаться local/obscured/transient и передаваться stdin после существующей validation, без logs/UI state. Background/disconnect/dispose/смена записи SHALL закрывать session и запрещать поздние команды, не заявляя остановку уже отправленной remote operation. Back/disconnect SHALL оставаться доступны во время managed operation.

#### Scenario: Target или pin изменился
- **WHEN** target/revision/pin изменяется при confirmation или await перед командой
- **THEN** новая privileged command не отправляется; поздний результат не изменяет новую страницу/session

#### Scenario: Неподтверждённый исход
- **WHEN** отправленная установка/удаление/managed apply теряет подтверждённый SSH результат
- **THEN** UI сообщает неопределённый исход без raw stderr/secrets и предлагает проверить фактическое состояние вместо автоматического повторения

#### Scenario: Конкурирующее действие
- **WHEN** managed create/apply уже выполняется и пользователь пытается reboot/remove/install/refresh/edit/delete
- **THEN** competing dispatch блокируется; разрешённые Back/disconnect не обещают остановку уже отправленной remote transaction

### Requirement: Локализация и существующий layout
Сведения, progress, errors и confirmations SHALL использовать RU/EN и существующую semantic palette light/dark. Detail SHALL сохранять две верхние карточки 50:50 в одну строку, full-width VPN-подключения ниже и доступную вертикальную прокрутку без horizontal overflow на узком viewport. Managed config/protocol logic SHALL оставаться отдельной capability; initial deployment SHALL не создавать managed connections автоматически. Новый SSH implementation, upgrade/downgrade и VM infrastructure SHALL отсутствовать; новые зависимости SHALL вводиться только при необходимом текущем consumer и отдельном обосновании.

#### Scenario: Узкий экран или смена языка
- **WHEN** страница/форма открыта в узком viewport либо пользователь меняет тему/язык
- **THEN** текст и controls доступны, две верхние карточки и отдельная секция сохраняются, pending action не дублируется и значения формы не теряются
