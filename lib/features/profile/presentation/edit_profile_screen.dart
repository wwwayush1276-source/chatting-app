import 'dart:async';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/errors/app_failure.dart';
import '../../auth/domain/user_profile.dart';
import '../data/profile_repository.dart';
import 'profile_avatar.dart';

class EditProfileScreen extends StatefulWidget {
  const EditProfileScreen({
    super.key,
    required this.profileRepository,
    required this.initialProfile,
  });

  final ProfileRepository profileRepository;
  final UserProfile initialProfile;

  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen> {
  final _formKey = GlobalKey<FormState>();
  final _picker = ImagePicker();

  late final TextEditingController _usernameController;
  late final TextEditingController _displayNameController;
  late final TextEditingController _bioController;

  late UserProfile _profile;
  bool _saving = false;
  bool _uploadingPhoto = false;
  String? _errorMessage;

  Timer? _availabilityTimer;
  bool _checkingUsername = false;
  bool? _usernameAvailable;

  @override
  void initState() {
    super.initState();
    _profile = widget.initialProfile;
    _usernameController =
        TextEditingController(text: widget.initialProfile.username);
    _displayNameController =
        TextEditingController(text: widget.initialProfile.displayName);
    _bioController = TextEditingController(text: widget.initialProfile.bio);
  }

  @override
  void dispose() {
    _availabilityTimer?.cancel();
    _usernameController.dispose();
    _displayNameController.dispose();
    _bioController.dispose();
    super.dispose();
  }

  void _onUsernameChanged(String value) {
    _availabilityTimer?.cancel();
    final normalized = ProfileRepository.normalizeUsername(value);
    if (normalized == _profile.username) {
      setState(() {
        _checkingUsername = false;
        _usernameAvailable = null;
      });
      return;
    }

    if (!ProfileRepository.usernameRegex.hasMatch(normalized)) {
      setState(() {
        _checkingUsername = false;
        _usernameAvailable = null;
      });
      return;
    }

    setState(() {
      _checkingUsername = true;
      _usernameAvailable = null;
    });

    _availabilityTimer = Timer(const Duration(milliseconds: 350), () async {
      try {
        final available =
            await widget.profileRepository.isUsernameAvailable(normalized);
        if (!mounted) return;
        if (ProfileRepository.normalizeUsername(_usernameController.text) ==
            normalized) {
          setState(() {
            _checkingUsername = false;
            _usernameAvailable = available;
          });
        }
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _checkingUsername = false;
          _usernameAvailable = null;
        });
      }
    });
  }

  Future<void> _pickAndUploadPhoto() async {
    setState(() {
      _errorMessage = null;
    });

    try {
      final picked = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1024,
        maxHeight: 1024,
        imageQuality: 85,
      );
      if (picked == null) return;

      setState(() => _uploadingPhoto = true);
      final bytes = await picked.readAsBytes();
      final updated = await widget.profileRepository.uploadAvatar(
        bytes: bytes,
        filename: picked.name,
        previousAvatarPath: _profile.avatarUrl,
      );

      if (!mounted) return;
      setState(() {
        _profile = updated;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Profile photo updated.')),
      );
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Could not select image: $e');
    } finally {
      if (mounted) {
        setState(() => _uploadingPhoto = false);
      }
    }
  }

  Future<void> _removePhoto() async {
    setState(() {
      _uploadingPhoto = true;
      _errorMessage = null;
    });
    try {
      final updated = await widget.profileRepository.removeAvatar(
        currentAvatarPath: _profile.avatarUrl,
      );
      if (!mounted) return;
      setState(() {
        _profile = updated;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Profile photo removed.')),
      );
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } finally {
      if (mounted) {
        setState(() => _uploadingPhoto = false);
      }
    }
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() {
      _saving = true;
      _errorMessage = null;
    });

    try {
      final updated = await widget.profileRepository.updateProfile(
        username: _usernameController.text,
        displayName: _displayNameController.text,
        bio: _bioController.text,
      );
      if (!mounted) return;
      Navigator.of(context).pop(updated);
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final busy = _saving || _uploadingPhoto;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Edit Profile'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(_profile),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Column(
                            children: [
                              Stack(
                                alignment: Alignment.center,
                                children: [
                                  ProfileAvatar(
                                    profileRepository: widget.profileRepository,
                                    displayName: _displayNameController.text
                                            .trim()
                                            .isNotEmpty
                                        ? _displayNameController.text
                                        : _profile.displayName,
                                    avatarPath: _profile.avatarUrl,
                                    radius: 44,
                                  ),
                                  if (_uploadingPhoto)
                                    const CircularProgressIndicator(),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 8,
                                children: [
                                  OutlinedButton.icon(
                                    onPressed: busy ? null : _pickAndUploadPhoto,
                                    icon: const Icon(Icons.photo_camera_outlined),
                                    label: const Text('Change Photo'),
                                  ),
                                  if (_profile.avatarUrl != null &&
                                      _profile.avatarUrl!.isNotEmpty)
                                    TextButton.icon(
                                      onPressed: busy ? null : _removePhoto,
                                      icon: const Icon(Icons.delete_outline),
                                      label: const Text('Remove'),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),
                        if (_errorMessage != null) ...[
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.errorContainer,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              _errorMessage!,
                              style: TextStyle(
                                color: theme.colorScheme.onErrorContainer,
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],
                        TextFormField(
                          controller: _usernameController,
                          enabled: !busy,
                          onChanged: _onUsernameChanged,
                          decoration: InputDecoration(
                            labelText: 'Unique Username',
                            hintText: 'lowercase letters, numbers, _',
                            prefixIcon: const Icon(Icons.alternate_email),
                            border: const OutlineInputBorder(),
                            suffixIcon: _checkingUsername
                                ? const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                  )
                                : _usernameAvailable == true
                                    ? const Icon(
                                        Icons.check_circle_outline,
                                        color: Colors.green,
                                      )
                                    : _usernameAvailable == false
                                        ? Icon(
                                            Icons.cancel_outlined,
                                            color: theme.colorScheme.error,
                                          )
                                        : null,
                          ),
                          validator: (value) {
                            final clean = ProfileRepository.normalizeUsername(
                              value ?? '',
                            );
                            if (!ProfileRepository.usernameRegex
                                .hasMatch(clean)) {
                              return '3–32 chars: lowercase a-z, 0-9, or _';
                            }
                            if (_usernameAvailable == false) {
                              return 'That username is already taken';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 14),
                        TextFormField(
                          controller: _displayNameController,
                          enabled: !busy,
                          decoration: const InputDecoration(
                            labelText: 'Display Name',
                            prefixIcon: Icon(Icons.person_outline),
                            border: OutlineInputBorder(),
                          ),
                          validator: (value) {
                            final clean = (value ?? '').trim();
                            if (clean.isEmpty || clean.length > 80) {
                              return 'Display name must be 1–80 characters';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 14),
                        TextFormField(
                          controller: _bioController,
                          enabled: !busy,
                          maxLines: 3,
                          maxLength: 280,
                          decoration: const InputDecoration(
                            labelText: 'Bio',
                            hintText: 'Tell people a bit about yourself',
                            alignLabelWithHint: true,
                            border: OutlineInputBorder(),
                          ),
                          validator: (value) {
                            if ((value ?? '').trim().length > 280) {
                              return 'Bio must be 280 characters or fewer';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: busy ? null : _save,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: _saving
                                ? const SizedBox(
                                    height: 20,
                                    width: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Text('Save Changes'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
