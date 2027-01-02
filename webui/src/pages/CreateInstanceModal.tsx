import { Modal } from 'bootstrap';
import { useEffect, useRef, useState } from 'react';
import { createInstance } from '../api/instances';
import { listNetworks } from '../api/networks';
import { getOperation } from '../api/operations';
import { useCapabilities } from '../api/capabilities';
import { getServerInfo } from '../api/server';
import { getVMImages } from '../api/vmImages';
import { ProvisioningView } from '../components/ProvisioningView';
import { Spinner } from '../components/Spinner';
import { vmImages } from '../data/vmImages';
import type { VMImageCatalog, VMImageEntry } from '../data/vmImages';
import type { LXDNetwork } from '../types/lxd';

interface Props {
  onCreated: () => void
  initialAlias?: string
  onClose?: () => void
}

interface NetworkInterfaceItem {
  network: string
  device: string
}

interface OperationLogItem {
  at: string
  description: string
}

const DEFAULT_NAT_NETWORK_NAME = 'default'
const IMDS_NETWORK_NAME = 'imds'
const IMDS_GATEWAY = '192.168.169.1'
const IMDS_AWS_COMPAT_ADDRESS = '169.254.169.254'

const DEVICE_NAME_PATTERN = /^[a-zA-Z][a-zA-Z0-9_.-]*$/
const FORWARDED_PORT_PATTERN = /^(\d{1,5}):(\d{1,5})\/(tcp|udp|both)$/i
const VM_NAME_ADJECTIVES = ['swift', 'brave', 'calm', 'silent', 'lucky', 'rapid', 'crisp', 'frosty']
const VM_NAME_NOUNS = ['otter', 'falcon', 'cedar', 'pine', 'ember', 'comet', 'delta', 'harbor']
const DEFAULT_IMAGE_ALIAS = 'ubuntu:26.04'

const LXD_TO_IMAGE_ARCH: Record<string, 'arm64' | 'amd64'> = {
  x86_64: 'amd64',
  amd64: 'amd64',
  aarch64: 'arm64',
  arm64: 'arm64',
}

const buildSourceImages = (catalog: VMImageCatalog, iso: boolean): { label: string; url: string; minCPU?: number; minMemoryMiB?: number }[] => {
  const entries = iso ? catalog.iso : catalog.cloud
  return entries.map((entry) => ({ label: entry.label, url: entry.url, minCPU: entry.minCPU, minMemoryMiB: entry.minMemoryMiB }))
}

// Empty for an x86_64 caked: its catalog has no IPSW entries (macOS guests need Apple Silicon).
const buildMacosIpswSources = (catalog: VMImageCatalog): { label: string; url: string; minCPU?: number; minMemoryMiB?: number }[] => {
  return catalog.ipsw.map((entry) => ({
    label: `${entry.label} – IPSW (Apple Silicon)`,
    url: entry.url,
    minCPU: entry.minCPU,
    minMemoryMiB: entry.minMemoryMiB,
  }))
}

// Raises cpu/memoryMB to the selected image's minCPU/minMemoryMiB, if any — never lowers a value
// the user already raised above the minimum. Mirrors VMImageEntry.applyMinimumResources(to:) in
// the native wizard (Sources/caker/Views/VirtualMachineWizard.swift).
const applyMinimumResources = (
  entry: Pick<VMImageEntry, 'minCPU' | 'minMemoryMiB'> | undefined,
  currentCpu: string,
  currentMemoryMB: string,
): { cpu: string; memoryMB: string } => {
  if (!entry) return { cpu: currentCpu, memoryMB: currentMemoryMB }

  const cpuValue = Number.parseInt(currentCpu, 10) || 0
  const memoryValue = Number.parseInt(currentMemoryMB, 10) || 0

  return {
    cpu: entry.minCPU ? String(Math.max(cpuValue, entry.minCPU)) : currentCpu,
    memoryMB: entry.minMemoryMiB ? String(Math.max(memoryValue, entry.minMemoryMiB)) : currentMemoryMB,
  }
}

// Autoinstall (PackerLite) drives the first-boot setup of an installer: an ISO (Linux, Windows) or an IPSW (macOS).
// A cloud image is already installed.
const isIsoImage = (value: string) => {
  const v = value.toLowerCase().trim()
  return v.startsWith('iso://') || v.endsWith('.iso')
}

const isIpswImage = (value: string) => {
  const v = value.toLowerCase().trim()
  return v.startsWith('ipsw://') || v.endsWith('.ipsw')
}

const isAutoInstallAllowed = (value: string) => isIsoImage(value) || isIpswImage(value)

// What `--macos-version` accepts (numeric identifiers; the old marketing names still work on the CLI).
const MACOS_VERSIONS = ['macos12', 'macos13', 'macos14', 'macos15', 'macos26', 'macos27']

const generateRandomVmName = () => {
  const adjective = VM_NAME_ADJECTIVES[Math.floor(Math.random() * VM_NAME_ADJECTIVES.length)]
  const noun = VM_NAME_NOUNS[Math.floor(Math.random() * VM_NAME_NOUNS.length)]
  const suffix = Math.floor(100 + Math.random() * 900)
  return `${adjective}-${noun}-${suffix}`
}

const suggestVmNameFromAlias = (value: string) => {
  const alias = value.trim()
  if (!alias) return generateRandomVmName()

  const withoutRemote = alias.includes(':') ? alias.split(':').slice(1).join(':') : alias
  const firstSegment = withoutRemote.split('/').filter(Boolean).slice(-1)[0] ?? withoutRemote
  const normalized = firstSegment
    .toLowerCase()
    .replace(/[^a-z0-9.-]+/g, '-')
    .replace(/-+/g, '-')
    .replace(/^-+|-+$/g, '')

  const base = normalized || 'vm'
  const prefix = generateRandomVmName()
  // const suffix = Math.floor(100 + Math.random() * 900)
  return `${prefix}-${base}`
}

const parseProgressPercent = (value: string | null) => {
  if (!value) return null
  const match = value.match(/(\d{1,3})\s*%/)
  if (!match) return null

  const progress = Number.parseInt(match[1], 10)
  if (!Number.isFinite(progress) || progress < 0 || progress > 100) return null
  return progress
}

/** The operation text carries the VM's VNC URL, password included: show it without. */
const hideVncUrl = (text: string) => text.replace(/vnc:\/\/\S+/gi, 'VNC')

/** PackerLite (or the macOS installer) is driving the VM from this point of the build. */
const isProvisioningStep = (text: string | null) => text !== null && /^provision/i.test(text.trim())

const cleanupModalArtifacts = () => {
  document.querySelectorAll('.modal-backdrop').forEach((element) => {
    element.remove()
  })
  document.body.classList.remove('modal-open')
  document.body.style.removeProperty('overflow')
  document.body.style.removeProperty('padding-right')
}

export function CreateInstanceModal({ onCreated, initialAlias, onClose }: Props) {
  const closeNotifiedRef = useRef(false)
  const sourceAlias = initialAlias?.trim() || ''
  const hasSourceContext = sourceAlias.length > 0

  const getInitialAlias = () => initialAlias?.trim() || DEFAULT_IMAGE_ALIAS

  const [activeTab, setActiveTab] = useState<'general' | 'system' | 'access' | 'network'>('general')
  const [name, setName] = useState(generateRandomVmName())
  const [nameEdited, setNameEdited] = useState(false)
  const [alias, setAlias] = useState(getInitialAlias())
  const [type, setType] = useState<'virtual-machine' | 'container'>('virtual-machine')
  const [description, setDescription] = useState('')
  const [cpu, setCpu] = useState('2')
  const [memoryMB, setMemoryMB] = useState('2048')
  const [diskGB, setDiskGB] = useState('20')
  const [user, setUser] = useState('admin')
  const [password, setPassword] = useState('')
  const [clearPassword, setClearPassword] = useState(false)
  const [mainGroup, setMainGroup] = useState('adm')
  const [otherGroups, setOtherGroups] = useState('sudo')
  const [sshAuthorizedKey, setSshAuthorizedKey] = useState('')
  const [forwardedPorts, setForwardedPorts] = useState('')
  const [netIfnames, setNetIfnames] = useState(true)
  const [autostart, setAutostart] = useState(false)
  const [bridgedNetwork, setBridgedNetwork] = useState(false)
  const [nested, setNested] = useState(false)
  const [dynamicPortForwarding, setDynamicPortForwarding] = useState(false)
  const [enableConsole, setEnableConsole] = useState(true)
  const [autoinstall, setAutoinstall] = useState(() => isAutoInstallAllowed(initialAlias?.trim() || DEFAULT_IMAGE_ALIAS))
  const capabilities = useCapabilities()
  const [provisionTemplate, setProvisionTemplate] = useState('')
  const [provisionVars, setProvisionVars] = useState<{ key: string; value: string }[]>([])
  const [macosVersion, setMacosVersion] = useState('')
  const [networks, setNetworks] = useState('')
  const [availableNetworks, setAvailableNetworks] = useState<LXDNetwork[]>([])
  const [imdsEnabled, setImdsEnabled] = useState(false)
  const [networkInterfaces, setNetworkInterfaces] = useState<NetworkInterfaceItem[]>([])
  const [selectedNetwork, setSelectedNetwork] = useState('')
  const [loadingNetworks, setLoadingNetworks] = useState(false)
  const [serverArch, setServerArch] = useState<'arm64' | 'amd64'>('amd64')
  // The connected caked's catalog (GET /1.0/vm-images); null until it arrives, or when caked
  // predates that endpoint — the copy bundled into the web UI at build time is used meanwhile.
  const [serverCatalog, setServerCatalog] = useState<VMImageCatalog | null>(null)
  const [networkLoadError, setNetworkLoadError] = useState<string | null>(null)
  const [networkInterfacesError, setNetworkInterfacesError] = useState<string | null>(null)
  const [forwardedPortsError, setForwardedPortsError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [activeOperationId, setActiveOperationId] = useState<string | null>(null)
  const [operationDescription, setOperationDescription] = useState<string | null>(null)
  const [operationStatus, setOperationStatus] = useState<string | null>(null)
  const [operationLog, setOperationLog] = useState<OperationLogItem[]>([])
  // The instance PackerLite is provisioning (autoinstall of an ISO or IPSW), to follow on screen.
  const [followName, setFollowName] = useState<string | null>(null)
  const [showFollow, setShowFollow] = useState(true)
  // Sticky: later progress updates replace the "Provisioning" text, but the VM stays on screen until the build ends.
  const [provisioningSeen, setProvisioningSeen] = useState(false)
  const [error, setError] = useState<string | null>(null)

  function defaultDeviceName(index: number, useNetIfnames: boolean = netIfnames) {
    return useNetIfnames ? `enp0s${index}` : `eth${index}`
  }

  function buildNetworkConfig(items: NetworkInterfaceItem[]) {
    if (items.length === 0 && !imdsEnabled) return ''

    const lines: string[] = ['#cloud-config', 'network:', '  version: 2', '  ethernets:']

    items.forEach((item) => {
      lines.push(`    ${item.device}:`)
      lines.push(`      # caker-network: ${item.network}`)
      lines.push('      dhcp4: true')
      lines.push('      dhcp6: true')
    })

    if (imdsEnabled) {
      // Mirrors the netplan caked itself generates for its auto-attached IMDS interface:
      // no IPv6, optional (won't block boot if the imds vmnet isn't up yet), and a static
      // route for the AWS-compat address since it isn't on-link on the imds subnet. The
      // imds network is excluded from manual selection, so it's appended after every
      // user-configured interface rather than looked up in `items`.
      const imdsDevice = defaultDeviceName(items.length)
      lines.push(`    ${imdsDevice}:`)
      lines.push(`      # caker-network: ${IMDS_NETWORK_NAME}`)
      lines.push('      dhcp4: true')
      lines.push('      dhcp6: false')
      lines.push('      optional: true')
      lines.push('      routes:')
      lines.push(`        - to: ${IMDS_AWS_COMPAT_ADDRESS}/32`)
      lines.push(`          via: ${IMDS_GATEWAY}`)
    }

    return lines.join('\n')
  }

  function syncInterfacesToConfig(items: NetworkInterfaceItem[]) {
    setNetworkInterfaces(items)
  }

  function findDefaultNatNetwork(items: LXDNetwork[]) {
    const managedNat = items.find((item) => item.managed && item.type === 'nat')

    if (managedNat) return managedNat

    const lxdbr0 = items.find((item) => item.name === DEFAULT_NAT_NETWORK_NAME)
    if (lxdbr0) return lxdbr0

    return items.find((item) => item.managed && item.type === 'nat') ?? null
  }

  function buildDefaultNetworkInterfaces(items: LXDNetwork[], useNetIfnames: boolean = netIfnames): NetworkInterfaceItem[] {
    const nat = findDefaultNatNetwork(items)
    if (!nat) return []

    return [{ network: nat.name, device: defaultDeviceName(0, useNetIfnames) }]
  }

  const resetForm = (nextAlias: string = getInitialAlias()) => {
    setActiveTab('general')
    setName(generateRandomVmName())
    setNameEdited(false)
    setAlias(nextAlias)
    setType('virtual-machine')
    setDescription('')
    setCpu('2')
    setMemoryMB('2048')
    setDiskGB('20')
    setUser('admin')
    setPassword('')
    setClearPassword(false)
    setMainGroup('adm')
    setOtherGroups('sudo')
    setSshAuthorizedKey('')
    setForwardedPorts('')
    setForwardedPortsError(null)
    setNetIfnames(true)
    setAutostart(false)
    setBridgedNetwork(false)
    setNested(false)
    setDynamicPortForwarding(false)
    setEnableConsole(false)
    setAutoinstall(isAutoInstallAllowed(nextAlias))
    setProvisionTemplate('')
    setProvisionVars([])
    setMacosVersion('')
    const defaultInterfaces = buildDefaultNetworkInterfaces(availableNetworks, true)
    syncInterfacesToConfig(defaultInterfaces)
    setNetworks('')
    setSelectedNetwork(defaultInterfaces[0]?.network ?? availableNetworks[0]?.name ?? '')
    setNetworkInterfacesError(null)
    setError(null)
    setBusy(false)
    setActiveOperationId(null)
    setOperationDescription(null)
    setOperationStatus(null)
    setOperationLog([])
    setFollowName(null)
    setProvisioningSeen(false)
  }

  const handleClose = () => {
    if (closeNotifiedRef.current) return
    closeNotifiedRef.current = true
    onClose?.()
  }

  const hasDuplicateDevice = (items: NetworkInterfaceItem[]) => {
    const names = items.map((item) => item.device.trim().toLowerCase()).filter(Boolean)
    return new Set(names).size !== names.length
  }

  const hasInvalidDeviceName = (items: NetworkInterfaceItem[]) =>
    items.some((item) => !DEVICE_NAME_PATTERN.test(item.device.trim()))

  const splitForwardedPorts = (value: string) =>
    value
      .split(/[,\n]/)
      .map((item) => item.trim())
      .filter(Boolean)

  const findInvalidForwardedPorts = (items: string[]) =>
    items.filter((item) => {
      const match = item.match(FORWARDED_PORT_PATTERN)
      if (!match) return true

      const hostPort = Number.parseInt(match[1], 10)
      const guestPort = Number.parseInt(match[2], 10)
      return hostPort < 1 || hostPort > 65535 || guestPort < 1 || guestPort > 65535
    })

  const updateForwardedPorts = (value: string) => {
    setForwardedPorts(value)

    const values = splitForwardedPorts(value)
    const invalid = findInvalidForwardedPorts(values)
    if (invalid.length > 0) {
      setForwardedPortsError('Forwarded ports must match host:guest/(tcp|udp|both) with ports between 1 and 65535')
      return
    }

    setForwardedPortsError(null)
  }

  const addNetworkInterface = () => {
    if (!selectedNetwork) return

    if (networkInterfaces.some((item) => item.network === selectedNetwork)) {
      setNetworkInterfacesError(`Network \"${selectedNetwork}\" is already added`)
      return
    }

    const next: NetworkInterfaceItem[] = [
      ...networkInterfaces,
      { network: selectedNetwork, device: defaultDeviceName(networkInterfaces.length) },
    ]
    setNetworkInterfacesError(null)
    syncInterfacesToConfig(next)
  }

  const removeNetworkInterface = (index: number) => {
    const next = networkInterfaces
      .filter((_, i) => i !== index)
      .map((item, i) => ({ ...item, device: defaultDeviceName(i) }))

    if (hasDuplicateDevice(next)) {
      setNetworkInterfacesError('Device names must be unique')
    } else if (hasInvalidDeviceName(next)) {
      setNetworkInterfacesError('Device names must start with a letter and contain only letters, digits, _, . or -')
    } else {
      setNetworkInterfacesError(null)
    }
    syncInterfacesToConfig(next)
  }

  const updateInterfaceDevice = (index: number, device: string) => {
    const value = device.trim()
    const next = networkInterfaces.map((item, i) => (i === index ? { ...item, device: value || defaultDeviceName(index) } : item))

    if (hasDuplicateDevice(next)) {
      setNetworkInterfacesError('Device names must be unique')
    } else if (hasInvalidDeviceName(next)) {
      setNetworkInterfacesError('Device names must start with a letter and contain only letters, digits, _, . or -')
    } else {
      setNetworkInterfacesError(null)
    }

    syncInterfacesToConfig(next)
  }

  useEffect(() => {
    getServerInfo()
      .then((r) => {
        const firstArch = r.data.metadata.environment.architectures?.[0]
        setServerArch(LXD_TO_IMAGE_ARCH[firstArch ?? ''] ?? 'amd64')
      })
      .catch(() => { /* keep default amd64 */ })

    getVMImages()
      .then((r) => {
        const catalog = r.data.metadata
        if (Array.isArray(catalog?.iso) && Array.isArray(catalog?.cloud)) {
          setServerCatalog({ iso: catalog.iso, cloud: catalog.cloud, ipsw: Array.isArray(catalog.ipsw) ? catalog.ipsw : [] })
        }
      })
      .catch(() => { /* older caked without /1.0/vm-images: keep the bundled catalog */ })
  }, [])

  useEffect(() => {
    setLoadingNetworks(true)
    setNetworkLoadError(null)

    listNetworks()
      .then((r) => {
        const allItems = r.data.metadata ?? []
        setImdsEnabled(allItems.some((net) => net.name === IMDS_NETWORK_NAME))

        const items = allItems.filter((net) => net.name !== IMDS_NETWORK_NAME)
        setAvailableNetworks(items)

        const defaultInterfaces = buildDefaultNetworkInterfaces(items)
        syncInterfacesToConfig(defaultInterfaces)
        setSelectedNetwork(defaultInterfaces[0]?.network ?? items[0]?.name ?? '')
        setNetworkInterfacesError(null)
      })
      .catch((e) => {
        setNetworkLoadError(String(e))
      })
      .finally(() => {
        setLoadingNetworks(false)
      })
  }, [])

  useEffect(() => {
    if (initialAlias?.trim()) {
      setAlias(initialAlias.trim())
      setAutoinstall(isAutoInstallAllowed(initialAlias.trim()))
      if (!nameEdited) {
        setName(suggestVmNameFromAlias(initialAlias))
      }
      setActiveTab('general')
    }
  }, [initialAlias, nameEdited])

  useEffect(() => {
    const el = document.getElementById('createInstanceModal')
    if (!el) return

    const handleShown = () => {
      closeNotifiedRef.current = false
    }

    const handleHidden = () => {
      resetForm()
      cleanupModalArtifacts()
      handleClose()
    }

    el.addEventListener('shown.bs.modal', handleShown)
    el.addEventListener('hidden.bs.modal', handleHidden)
    return () => {
      el.removeEventListener('shown.bs.modal', handleShown)
      el.removeEventListener('hidden.bs.modal', handleHidden)
    }
  }, [onClose])

  useEffect(() => {
    if (!activeOperationId) return

    let cancelled = false

    const pollOperation = async () => {
      try {
        const response = await getOperation(activeOperationId)
        if (cancelled) return

        const operation = response.data.metadata
        const nextDescription = operation.description || null
        setOperationDescription(nextDescription)
        setOperationStatus(operation.status || null)

        if (operation.metadata?.provisioning === 'true' || isProvisioningStep(nextDescription)) {
          setProvisioningSeen(true)
        }

        if (nextDescription) {
          setOperationLog((prev) => {
            if (prev.length > 0 && prev[prev.length - 1].description === nextDescription) {
              return prev
            }

            const next = [
              ...prev,
              {
                at: new Date().toLocaleTimeString(),
                description: nextDescription,
              },
            ]

            return next.slice(-8)
          })
        }

        if (operation.status === 'Success') {
          setBusy(false)
          setActiveOperationId(null)
          const modalEl = document.getElementById('createInstanceModal')
          if (modalEl) {
            const modal = Modal.getInstance(modalEl) ?? Modal.getOrCreateInstance(modalEl)
            modal.hide()
            window.setTimeout(cleanupModalArtifacts, 0)
          }
          onCreated()
          return
        }

        if (operation.status === 'Failure') {
          setBusy(false)
          setActiveOperationId(null)
          setError(operation.error || 'Build failed')
          return
        }

        window.setTimeout(pollOperation, 1000)
      } catch (e) {
        if (cancelled) return
        setBusy(false)
        setActiveOperationId(null)
        setError(String(e))
      }
    }

    pollOperation()

    return () => {
      cancelled = true
    }
  }, [activeOperationId, onCreated])

  const handleSubmit = async () => {
    if (!name.trim()) return

    if (hasDuplicateDevice(networkInterfaces)) {
      setNetworkInterfacesError('Device names must be unique')
      return
    }

    if (hasInvalidDeviceName(networkInterfaces)) {
      setNetworkInterfacesError('Device names must start with a letter and contain only letters, digits, _, . or -')
      return
    }

    const normalizedForwardedPorts = splitForwardedPorts(forwardedPorts)
    const invalidForwardedPorts = findInvalidForwardedPorts(normalizedForwardedPorts)
    if (invalidForwardedPorts.length > 0) {
      setForwardedPortsError('Forwarded ports must match host:guest/(tcp|udp|both) with ports between 1 and 65535')
      return
    }

    setBusy(true)
    setError(null)
    try {
      const cpuValue = Math.max(1, Number.parseInt(cpu, 10) || 1)
      const memoryValue = Math.max(256, Number.parseInt(memoryMB, 10) || 512)
      const diskValue = Math.max(1, Number.parseInt(diskGB, 10) || 10)
      const normalizedOtherGroups = otherGroups
        .split(',')
        .map((value) => value.trim())
        .filter(Boolean)
      const devices = networkInterfaces.reduce<Record<string, Record<string, string>>>((acc, iface) => {
        acc[iface.device] = {
          type: 'nic',
          name: iface.device,
          network: iface.network,
        }
        return acc
      }, {})

      const config: Record<string, string> = {
        'limits.cpu': String(cpuValue),
        'limits.memory': `${memoryValue}MB`,
        'limits.disk': `${diskValue}GB`,
        'boot.autostart': String(autostart),
      }

      if (networks.trim()) {
        config['cloud-init.network-config'] = networks.trim()
      }

      if (sshAuthorizedKey.trim()) {
        const keyName = user.trim() || 'default'
        config[`cloud-init.ssh-keys.${keyName}`] = sshAuthorizedKey.trim()
      }

      // PackerLite options only mean something with autoinstall.
      const vars = provisionVars.reduce<Record<string, string>>((acc, v) => {
        if (v.key.trim()) acc[v.key.trim()] = v.value
        return acc
      }, {})
      const provisioning = {
        ...(provisionTemplate.trim() ? { provision_template: provisionTemplate } : {}),
        ...(Object.keys(vars).length > 0 ? { provision_vars: vars } : {}),
        ...(isIpswImage(alias) && macosVersion ? { macos_version: macosVersion } : {}),
      }

      const response = await createInstance({
        name: name.trim(),
        type: type,
        description: description,
        source: { type: 'image', alias },
        config: config,
        ...(Object.keys(devices).length > 0 ? { devices } : {user: "admin"}),
        ...(user.trim() ? { user: user.trim() } : {}),
        ...(password.trim() ? { password: password.trim() } : { password: "admin" }),
        clearPassword: clearPassword,
        ...(mainGroup.trim() ? { mainGroup: mainGroup.trim() } : { mainGroup: "admin" }),
        ...(normalizedOtherGroups.length > 0 ? { other_groups: normalizedOtherGroups } : { other_groups: ["sudo"] }),
        ...(normalizedForwardedPorts.length > 0 ? { forwarded_ports: normalizedForwardedPorts } : {}),
        net_ifnames: netIfnames,
        autostart: autostart,
        autoinstall: autoinstall && isAutoInstallAllowed(alias),
        ...(autoinstall && isAutoInstallAllowed(alias) ? provisioning : {}),
        bridged_network: bridgedNetwork,
        nested: nested,
        dynamic_port_forwarding: dynamicPortForwarding,
        enable_console: enableConsole,
      })

      const operation = response.data.metadata
      const operationId = operation.id || response.data.operation.split('/').filter(Boolean).pop() || null

      if (!operationId) {
        throw new Error('Unable to track build operation')
      }

      const initialDescription = operation.description || 'Starting build…'
      setOperationDescription(initialDescription)
      setOperationStatus(operation.status || 'Running')
      setOperationLog([
        {
          at: new Date().toLocaleTimeString(),
          description: initialDescription,
        },
      ])
      setFollowName(autoinstall && isAutoInstallAllowed(alias) ? name.trim() : null)
      setProvisioningSeen(false)
      setShowFollow(true)
      setActiveOperationId(operationId)
    } catch (e) {
      setBusy(false)
      // caked explains a refused request (400) in its `error` field.
      setError((e as { response?: { data?: { error?: string } } })?.response?.data?.error || String(e))
    }
  }

  const assignRandomName = () => {
    setName(generateRandomVmName())
    setNameEdited(true)
  }

  const operationProgress = parseProgressPercent(operationDescription)

  // What this caked can't do: a name too long for its cake home (the VM's sockets live under it), a guest it can't run.
  const nameProblem =
    capabilities && name.trim().length > capabilities.max_virtual_machine_name_length
      ? `The name can't be longer than ${capabilities.max_virtual_machine_name_length} characters on this host.`
      : null
  const guestProblem = (() => {
    // Same rule as caked's build options: Debian 12+ images refuse the default 'admin' account.
    // Not for a container or another OCI image: no installer creates the user there.
    if (!isIpswImage(alias) && !/^(docker|ocis?):\/\//i.test(alias) && /debian/i.test(alias) && (user.trim() || 'admin') === 'admin') {
      return "Debian images no longer allow the user 'admin': choose another user name in the Access tab."
    }
    if (!capabilities) return null
    if (isIpswImage(alias) && !capabilities.supports_macos_guests) return 'This host cannot run macOS guests (they need Apple silicon).'
    if (/windows|win1[01]/i.test(alias) && isIsoImage(alias) && !capabilities.supports_windows_guests) {
      return 'This host (the App Store build) cannot install or run Windows guests.'
    }
    return null
  })()

  const imageCatalog = serverCatalog ?? vmImages[serverArch]
  const macosIpswSources = buildMacosIpswSources(imageCatalog)
  const cloudSources = buildSourceImages(imageCatalog, false)
  const isoSources = buildSourceImages(imageCatalog, true)
  const imageSourcesByUrl = new Map(
    [...macosIpswSources, ...cloudSources, ...isoSources].map((entry) => [entry.url, entry]),
  )

  const onSelectAlias = (value: string) => {
    setAlias(value)
    setAutoinstall(isAutoInstallAllowed(value))

    const { cpu: nextCpu, memoryMB: nextMemoryMB } = applyMinimumResources(imageSourcesByUrl.get(value), cpu, memoryMB)
    setCpu(nextCpu)
    setMemoryMB(nextMemoryMB)
  }

  return (
    <div
      className="modal fade"
      id="createInstanceModal"
      tabIndex={-1}
      aria-hidden="true"
    >
      <div className="modal-dialog modal-lg modal-fullscreen-sm-down">
        <div className="modal-content">
          <div className="modal-header">
            <div>
              <h5 className="modal-title mb-1">New Instance</h5>
              {hasSourceContext && (
                <div className="small text-muted d-flex align-items-center gap-2">
                  <span className="badge bg-info-subtle text-info-emphasis border">Source: remote image</span>
                  <span>{sourceAlias}</span>
                </div>
              )}
            </div>
            <button
              type="button"
              className="btn-close"
              data-bs-dismiss="modal"
              aria-label="Close"
              disabled={busy}
              onClick={handleClose}
            />
          </div>
          <div className="modal-body">
            {error && <div className="alert alert-danger">{error}</div>}
            {busy && activeOperationId && (
              <div className="alert alert-info d-flex align-items-start gap-2">
                <Spinner size="sm" />
                <div>
                  <div className="fw-medium">Build in progress</div>
                  <div className="small">{operationDescription ? hideVncUrl(operationDescription) : 'Waiting for status update…'}</div>
                  {operationStatus && (
                    <div className="small text-muted">Status: {operationStatus}</div>
                  )}
                  {operationProgress !== null && (
                    <>
                      <div className="progress mt-2" role="progressbar" aria-label="Build progress" aria-valuenow={operationProgress} aria-valuemin={0} aria-valuemax={100}>
                        <div
                          className="progress-bar progress-bar-striped progress-bar-animated"
                          style={{ width: `${operationProgress}%` }}
                        >
                          {operationProgress}%
                        </div>
                      </div>
                      <div className="small text-muted mt-1">Estimated progress extracted from operation message</div>
                    </>
                  )}
                  {operationLog.length > 1 && (
                    <details className="mt-2">
                      <summary className="small fw-medium" style={{ cursor: 'pointer' }}>
                        Operation updates ({operationLog.length})
                      </summary>
                      <ul className="small mb-0 ps-3 mt-1">
                        {operationLog.map((entry, index) => (
                          <li key={`${entry.at}-${index}`}>
                            <span className="text-muted me-1">[{entry.at}]</span>
                            <span>{hideVncUrl(entry.description)}</span>
                          </li>
                        ))}
                      </ul>
                    </details>
                  )}
                </div>
              </div>
            )}
            {busy && activeOperationId && followName && provisioningSeen && (
              <>
                <div className="form-check form-switch mb-2">
                  <input
                    className="form-check-input"
                    type="checkbox"
                    role="switch"
                    id="create-follow-provisioning"
                    checked={showFollow}
                    onChange={(e) => setShowFollow(e.target.checked)}
                  />
                  <label className="form-check-label" htmlFor="create-follow-provisioning">
                    Follow provisioning on screen
                  </label>
                </div>
                {showFollow && <ProvisioningView name={followName} />}
              </>
            )}
            <ul className="nav nav-tabs mb-3 flex-nowrap overflow-x-auto overflow-y-hidden" role="tablist">
              <li className="nav-item" role="presentation">
                <button
                  type="button"
                  className={`nav-link text-nowrap ${activeTab === 'general' ? 'active' : ''}`}
                  onClick={() => setActiveTab('general')}
                >
                  General
                </button>
              </li>
              <li className="nav-item" role="presentation">
                <button
                  type="button"
                  className={`nav-link text-nowrap ${activeTab === 'system' ? 'active' : ''}`}
                  onClick={() => setActiveTab('system')}
                >
                  System
                </button>
              </li>
              <li className="nav-item" role="presentation">
                <button
                  type="button"
                  className={`nav-link text-nowrap ${activeTab === 'access' ? 'active' : ''}`}
                  onClick={() => setActiveTab('access')}
                >
                  Access
                </button>
              </li>
              <li className="nav-item" role="presentation">
                <button
                  type="button"
                  className={`nav-link text-nowrap ${activeTab === 'network' ? 'active' : ''}`}
                  onClick={() => setActiveTab('network')}
                >
                  Network
                </button>
              </li>
            </ul>

            <div className="tab-content">
              <div className={`tab-pane fade ${activeTab === 'general' ? 'show active' : ''}`}>
                <div className="mb-3">
                  <label className="form-label fw-medium">Name</label>
                  <div className="input-group">
                    <input
                      className={`form-control${nameProblem ? ' is-invalid' : ''}`}
                      value={name}
                      onChange={(e) => {
                        setName(e.target.value)
                        setNameEdited(true)
                      }}
                      placeholder="my-vm"
                      maxLength={capabilities?.max_virtual_machine_name_length || undefined}
                    />
                    <button
                      type="button"
                      className="btn btn-outline-secondary"
                      onClick={assignRandomName}
                    >
                      Random
                    </button>
                  </div>
                  {nameProblem ? (
                    <div className="text-danger small mt-1">{nameProblem}</div>
                  ) : capabilities ? (
                    <div className="form-text">Up to {capabilities.max_virtual_machine_name_length} characters on this host.</div>
                  ) : null}
                </div>
                <div className="mb-3">
                  <label className="form-label fw-medium">Type</label>
                  <select
                    className="form-select"
                    value={type}
                    onChange={(e) =>
                      setType(e.target.value as 'virtual-machine' | 'container')
                    }
                  >
                    <option value="virtual-machine">Virtual Machine</option>
                    <option value="container">Container</option>
                  </select>
                </div>
                <div className="mb-3">
                  <label className="form-label fw-medium">Image alias or ISO</label>
                  <select
                    className="form-select"
                    value={alias}
                    onChange={(e) => onSelectAlias(e.target.value)}
                  >
                    <option value="">Select or type image alias...</option>
                    {macosIpswSources.length > 0 && capabilities?.supports_macos_guests !== false && (
                      <optgroup label="macOS IPSW">
                        {macosIpswSources.map((opt) => (
                          <option key={opt.url} value={opt.url}>
                            {opt.label}
                          </option>
                        ))}
                      </optgroup>
                    )}
                    <optgroup label="Cloud Images">
                      {cloudSources.map((opt) => (
                        <option key={opt.url} value={opt.url}>
                          {opt.label}
                        </option>
                      ))}
                    </optgroup>
                    <optgroup label="ISOs">
                      {isoSources.map((opt) => (
                        <option key={opt.url} value={opt.url}>
                          {opt.label}
                        </option>
                      ))}
                    </optgroup>
                  </select>
                  <input
                    type="text"
                    className="form-control mt-2"
                    value={alias}
                    onChange={(e) => onSelectAlias(e.target.value)}
                    placeholder="ubuntu:22.04"
                  />
                  {(() => {
                    const selected = imageSourcesByUrl.get(alias)
                    if (!selected?.minCPU && !selected?.minMemoryMiB) return null
                    return (
                      <div className="form-text">
                        Requires at least {selected.minCPU ?? 1} CPU{(selected.minCPU ?? 1) > 1 ? 's' : ''} and {Math.round((selected.minMemoryMiB ?? 0) / 1024)} GB memory — applied automatically on the System tab.
                      </div>
                    )
                  })()}
                  {guestProblem && <div className="text-danger small mt-1">{guestProblem}</div>}
                </div>
                <div className="mb-0">
                  <label className="form-label fw-medium">Description</label>
                  <input
                    className="form-control"
                    value={description}
                    onChange={(e) => setDescription(e.target.value)}
                    placeholder="Optional"
                  />
                </div>
              </div>

              <div className={`tab-pane fade ${activeTab === 'system' ? 'show active' : ''}`}>
                <div className="row g-3">
                  <div className="col-md-4">
                    <label className="form-label fw-medium">CPU</label>
                    <input
                      type="number"
                      min={imageSourcesByUrl.get(alias)?.minCPU ?? 1}
                      className="form-control"
                      value={cpu}
                      onChange={(e) => setCpu(e.target.value)}
                      placeholder="2"
                    />
                  </div>
                  <div className="col-md-4">
                    <label className="form-label fw-medium">Memory (MB)</label>
                    <input
                      type="number"
                      min={imageSourcesByUrl.get(alias)?.minMemoryMiB ?? 256}
                      step={256}
                      className="form-control"
                      value={memoryMB}
                      onChange={(e) => setMemoryMB(e.target.value)}
                      placeholder="2048"
                    />
                  </div>
                  <div className="col-md-4">
                    <label className="form-label fw-medium">Disk size (GB)</label>
                    <input
                      type="number"
                      min={1}
                      className="form-control"
                      value={diskGB}
                      onChange={(e) => setDiskGB(e.target.value)}
                      placeholder="20"
                    />
                  </div>
                </div>
                <div className="mt-3">
                  <div className="form-check form-switch mb-2">
                    <input
                      className="form-check-input"
                      type="checkbox"
                      id="create-autostart"
                      checked={autostart}
                      onChange={(e) => setAutostart(e.target.checked)}
                    />
                    <label className="form-check-label" htmlFor="create-autostart">Autostart</label>
                  </div>
                  <div className="form-check form-switch mb-2">
                    <input
                      className="form-check-input"
                      type="checkbox"
                      id="create-nested"
                      checked={nested}
                      onChange={(e) => setNested(e.target.checked)}
                    />
                    <label className="form-check-label" htmlFor="create-nested">Nested virtualization</label>
                  </div>
                  <div className="form-check form-switch mb-2">
                    <input
                      className="form-check-input"
                      type="checkbox"
                      id="create-net-ifnames"
                      checked={netIfnames}
                      onChange={(e) => {
                        const checked = e.target.checked
                        setNetIfnames(checked)
                        const renamed = networkInterfaces.map((item, index) => ({
                          ...item,
                          device: defaultDeviceName(index, checked),
                        }))
                        syncInterfacesToConfig(renamed)
                        setNetworkInterfacesError(null)
                      }}
                    />
                    <label className="form-check-label" htmlFor="create-net-ifnames">Use net.ifnames</label>
                  </div>
                  <div className="form-check form-switch mb-2">
                    <input
                      className="form-check-input"
                      type="checkbox"
                      id="create-bridged-network"
                      checked={bridgedNetwork}
                      onChange={(e) => setBridgedNetwork(e.target.checked)}
                    />
                    <label className="form-check-label" htmlFor="create-bridged-network">Bridged network</label>
                  </div>
                  <div className="form-check form-switch">
                    <input
                      className="form-check-input"
                      type="checkbox"
                      id="create-dynamic-port-forwarding"
                      checked={dynamicPortForwarding}
                      onChange={(e) => setDynamicPortForwarding(e.target.checked)}
                    />
                    <label className="form-check-label" htmlFor="create-dynamic-port-forwarding">Dynamic port forwarding</label>
                  </div>
                  <div className="form-check form-switch mt-2">
                    <input
                      className="form-check-input"
                      type="checkbox"
                      id="create-enable-console"
                      checked={enableConsole}
                      onChange={(e) => setEnableConsole(e.target.checked)}
                    />
                    <label className="form-check-label" htmlFor="create-enable-console">Enable log console</label>
                  </div>
                  <div className="form-check form-switch mt-2">
                    <input
                      className="form-check-input"
                      type="checkbox"
                      id="create-autoinstall"
                      checked={autoinstall}
                      disabled={!isAutoInstallAllowed(alias)}
                      onChange={(e) => setAutoinstall(e.target.checked)}
                    />
                    <label className={`form-check-label${!isAutoInstallAllowed(alias) ? ' text-muted' : ''}`} htmlFor="create-autoinstall">
                      Autoinstall
                      {!isAutoInstallAllowed(alias) && <span className="ms-1 small">(ISO or IPSW only)</span>}
                    </label>
                  </div>

                  {autoinstall && isAutoInstallAllowed(alias) && (
                    <div className="border rounded p-3 mt-3">
                      <div className="fw-medium mb-1">Unattended setup (PackerLite)</div>
                      <p className="small text-muted mb-3">
                        After the installer finishes, caked drives the first-boot setup (macOS Setup Assistant, a Linux installer) with a
                        built-in template chosen from the image{isIpswImage(alias) ? ' and its macOS version' : ' and its distribution'}. The user
                        and password of the Access tab are the account it creates. Windows ISOs are installed without a template.
                      </p>

                      {isIpswImage(alias) && (
                        <div className="mb-3">
                          <label className="form-label fw-medium" htmlFor="create-macos-version">macOS version</label>
                          <select
                            id="create-macos-version"
                            className="form-select"
                            value={macosVersion}
                            onChange={(e) => setMacosVersion(e.target.value)}
                          >
                            <option value="">Auto-detect from the IPSW file name</option>
                            {MACOS_VERSIONS.map((v) => (
                              <option key={v} value={v}>{v}</option>
                            ))}
                          </select>
                          <div className="form-text">Only needed when the file name doesn't tell (it selects the built-in template).</div>
                        </div>
                      )}

                      <div className="mb-3">
                        <div className="d-flex justify-content-between align-items-end">
                          <label className="form-label fw-medium" htmlFor="create-provision-template">Provisioning template (optional)</label>
                          <label className="btn btn-outline-secondary btn-sm mb-2">
                            Load file…
                            <input
                              type="file"
                              accept=".yaml,.yml,.packerlite"
                              hidden
                              onChange={async (e) => {
                                const file = e.target.files?.[0]
                                if (file) setProvisionTemplate(await file.text())
                                e.target.value = ''
                              }}
                            />
                          </label>
                        </div>
                        <textarea
                          id="create-provision-template"
                          className="form-control font-monospace"
                          rows={6}
                          value={provisionTemplate}
                          onChange={(e) => setProvisionTemplate(e.target.value)}
                          placeholder="Left empty, the built-in template for this image is used. A distribution without one needs a template here."
                          style={{ fontSize: '0.8rem' }}
                        />
                      </div>

                      <div>
                        <div className="d-flex justify-content-between align-items-center mb-1">
                          <span className="form-label fw-medium mb-0">Template variables</span>
                          <button
                            type="button"
                            className="btn btn-outline-secondary btn-sm"
                            onClick={() => setProvisionVars([...provisionVars, { key: '', value: '' }])}
                          >
                            <i className="bi bi-plus-lg me-1" />
                            Add variable
                          </button>
                        </div>
                        <div className="form-text mb-2">
                          Values for <code>{'${var.<name>}'}</code> in the template, added to the variables stored on this host. Names and values
                          can't hold <code>=</code> or <code>|</code> (hostname, username, password and ssh_authorized_key are set by caked).
                        </div>
                        {provisionVars.map((v, index) => (
                          <div className="input-group input-group-sm mb-2" key={index}>
                            <input
                              className="form-control"
                              placeholder="name"
                              value={v.key}
                              onChange={(e) => setProvisionVars(provisionVars.map((x, i) => (i === index ? { ...x, key: e.target.value } : x)))}
                            />
                            <input
                              className="form-control"
                              placeholder="value"
                              type={/password|secret|token/i.test(v.key) ? 'password' : 'text'}
                              value={v.value}
                              onChange={(e) => setProvisionVars(provisionVars.map((x, i) => (i === index ? { ...x, value: e.target.value } : x)))}
                            />
                            <button
                              type="button"
                              className="btn btn-outline-danger"
                              onClick={() => setProvisionVars(provisionVars.filter((_, i) => i !== index))}
                            >
                              <i className="bi bi-trash" />
                            </button>
                          </div>
                        ))}
                      </div>
                    </div>
                  )}
                </div>
              </div>

              <div className={`tab-pane fade ${activeTab === 'access' ? 'show active' : ''}`}>
                <div className="row g-3">
                  <div className="col-md-6">
                    <label className="form-label fw-medium">User</label>
                    <input
                      className="form-control"
                      value={user}
                      onChange={(e) => setUser(e.target.value)}
                      placeholder="admin"
                    />
                  </div>
                  <div className="col-md-6">
                    <label className="form-label fw-medium">Password</label>
                    <input
                      type="password"
                      className="form-control"
                      value={password}
                      onChange={(e) => setPassword(e.target.value)}
                      placeholder="admin (if empty)"
                    />
                    <div className="form-check mt-2">
                      <input
                        className="form-check-input"
                        type="checkbox"
                        id="create-clear-password"
                        checked={clearPassword}
                        onChange={(e) => setClearPassword(e.target.checked)}
                      />
                      <label className="form-check-label text-nowrap" htmlFor="create-clear-password">Allow SSH password authentication</label>
                    </div>
                  </div>
                  <div className="col-md-6">
                    <label className="form-label fw-medium">Main group</label>
                    <input
                      className="form-control"
                      value={mainGroup}
                      onChange={(e) => setMainGroup(e.target.value)}
                      placeholder="adm"
                    />
                  </div>
                  <div className="col-md-6">
                    <label className="form-label fw-medium text-nowrap">Other groups (comma-separated)</label>
                    <input
                      className="form-control"
                      value={otherGroups}
                      onChange={(e) => setOtherGroups(e.target.value)}
                      placeholder="sudo,docker"
                    />
                  </div>
                  <div className="col-12">
                    <label className="form-label fw-medium">SSH authorized key</label>
                    <textarea
                      className="form-control"
                      rows={3}
                      value={sshAuthorizedKey}
                      onChange={(e) => setSshAuthorizedKey(e.target.value)}
                      placeholder="ssh-ed25519 AAAA... user@host"
                    />
                  </div>
                  <div className="col-12">
                    <label className="form-label fw-medium">Forwarded ports (comma or newline separated)</label>
                    <textarea
                      className="form-control"
                      rows={2}
                      value={forwardedPorts}
                      onChange={(e) => updateForwardedPorts(e.target.value)}
                      placeholder="2022:22/tcp,8080:80/tcp"
                    />
                    {forwardedPortsError && <div className="text-danger small mt-1">{forwardedPortsError}</div>}
                  </div>
                </div>
              </div>

              <div className={`tab-pane fade ${activeTab === 'network' ? 'show active' : ''}`}>
                <label className="form-label fw-medium">Network interfaces</label>
                <div className="input-group mb-2">
                  <select
                    className="form-select"
                    value={selectedNetwork}
                    onChange={(e) => setSelectedNetwork(e.target.value)}
                    disabled={loadingNetworks || availableNetworks.length === 0}
                  >
                    {availableNetworks.length === 0 && (
                      <option value="">{loadingNetworks ? 'Loading networks…' : 'No networks available'}</option>
                    )}
                    {availableNetworks.map((net) => (
                      <option key={net.name} value={net.name}>{net.name}</option>
                    ))}
                  </select>
                  <button
                    type="button"
                    className="btn btn-outline-primary"
                    onClick={addNetworkInterface}
                    disabled={
                      !selectedNetwork
                      || loadingNetworks
                      || availableNetworks.length === 0
                      || networkInterfaces.some((item) => item.network === selectedNetwork)
                    }
                  >
                    Add interface
                  </button>
                </div>
                {networkLoadError && <div className="text-danger small mb-2">{networkLoadError}</div>}
                {networkInterfacesError && <div className="text-danger small mb-2">{networkInterfacesError}</div>}

                {networkInterfaces.length > 0 && (
                  <div className="border rounded p-2 mb-2">
                    {networkInterfaces.map((iface, index) => (
                      <div key={`${iface.network}-${index}`} className="row g-2 align-items-center mb-2">
                        <div className="col-5">
                          <input className="form-control" value={iface.network} readOnly />
                        </div>
                        <div className="col-5">
                          <input
                            className="form-control"
                            value={iface.device}
                            onChange={(e) => updateInterfaceDevice(index, e.target.value)}
                            placeholder={defaultDeviceName(index)}
                          />
                        </div>
                        <div className="col-2 text-end">
                          <button
                            type="button"
                            className="btn btn-outline-danger btn-sm"
                            onClick={() => removeNetworkInterface(index)}
                          >
                            Remove
                          </button>
                        </div>
                      </div>
                    ))}
                  </div>
                )}

                <div className="d-flex justify-content-between align-items-center">
                  <label className="form-label fw-medium mb-0">Networks config</label>
                  <button
                    type="button"
                    className="btn btn-outline-secondary btn-sm"
                    disabled={networkInterfaces.length === 0}
                    onClick={() => setNetworks(buildNetworkConfig(networkInterfaces))}
                  >
                    Generate from interfaces
                  </button>
                </div>
                <textarea
                  className="form-control mt-2"
                  rows={4}
                  value={networks}
                  onChange={(e) => setNetworks(e.target.value)}
                  placeholder="Leave empty to let caked manage cloud-init networking automatically"
                />
                <div className="form-text">
                  Left empty, caked fills in cloud-init networking automatically. Click "Generate from interfaces" for an editable starting template, or write YAML manually. Sent as <code>network_config</code>.
                </div>
              </div>
            </div>
          </div>
          <div className="modal-footer">
            <button
              type="button"
              className="btn btn-secondary"
              data-bs-dismiss="modal"
              disabled={busy}
              onClick={handleClose}
            >
              Cancel
            </button>
            <button
              type="button"
              className="btn btn-primary"
              disabled={busy || !name.trim() || Boolean(forwardedPortsError) || Boolean(nameProblem) || Boolean(guestProblem)}
              onClick={handleSubmit}
            >
              {busy ? <><Spinner size="sm" /> <span className="ms-1">Building...</span></> : 'Create'}
            </button>
          </div>
        </div>
      </div>
    </div>
  )
}
